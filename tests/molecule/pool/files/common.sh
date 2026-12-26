#!/usr/bin/env bash
# Sourced: a volume group `$vg` on sparse loop devices ($1: how many, $2: size), and how the
# tests ask the tool. Everything is removed on exit.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
vg="vg-k8slab-test"
storage=k8slab-test
loops=()

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

cleanup() {
  for name in $(lxc list --format csv --columns n '^k8slab-test-' </dev/null); do lxc delete --force "$name" </dev/null; done
  if lxc storage show $storage >/dev/null 2>&1 </dev/null; then
    for image in $(lxc query "/1.0/storage-pools/$storage/volumes/image" </dev/null | grep -o '[0-9a-f]\{64\}'); do lxc image delete "$image" </dev/null || true; done
    lxc storage delete $storage </dev/null || true
  fi
  vgremove --force --force --yes $vg >/dev/null 2>&1 || true
  dmsetup remove --force k8slab-test-disk >/dev/null 2>&1 || true
  for loop in "${loops[@]}"; do
    wipefs --all --quiet "$loop" || true
    losetup --detach "$loop" || true
  done
  rm -rf /run/k8slab-pool-test "$here"/disk-*
}
trap cleanup EXIT
PATH=$PATH:/snap/bin

disks() {
  for n in $(seq "$1"); do
    truncate --size="$2" "$here/disk-$n"
    loops+=("$(losetup --find --show "$here/disk-$n")")
    kind "${loops[-1]}" 0
  done
}

# 0: the kernel takes the disk for an SSD, 1: for a hard disk.
kind() { echo "$2" >"/sys/block/$(basename "$(readlink -f "$1")")/queue/rotational"; }

join() { local IFS=,; echo "$*"; }

# <check|apply> <key>=<value>...: the tool with these settings on top of the test's own.
ask() {
  local command=$1
  shift
  python3 "$here/tool.py" "$command" "$(python3 - "$vg" "$storage" "$@" <<'P'
import json, sys
settings = {"vg": sys.argv[1], "storage_pool": sys.argv[2], "name": "nodes", "type": "linear", "size_gib": 1, "max_size_gib": 3,
            "autoextend": {"threshold": 70, "percent": 20}, "images_gib": 0}
for argument in sys.argv[3:]:
    key, value = argument.split("=", 1)
    if key == "devices":
        value = value.split(",")
    elif value[0] in "0123456789{" or value in ("true", "false", "null"):
        value = json.loads(value)
    settings[key] = value
print(json.dumps(settings))
P
)"
}

# <what> <pattern> <command> <key>=<value>...
expect() {
  local what=$1 pattern=$2 answer
  shift 2
  answer=$(ask "$@" 2>&1) || true
  grep -Eq "$pattern" <<<"$answer" || fail "$what: expected '$pattern', got: $answer"
  echo "ok: $what"
}

state() { python3 "$here/tool.py" status --json | python3 -c 'import json, sys; print(json.load(sys.stdin)[sys.argv[1]])' "$1"; }
