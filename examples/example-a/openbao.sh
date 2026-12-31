#!/usr/bin/env bash
# OpenBao of the platform, from the runner: what the `openbao-…` and `secret-…` targets of the Makefile run. Needs kubectl, openssl and
# credentials/<cluster>.kubeconfig. `bao` runs inside the Pod; a token of ten minutes is made for each call and revoked at its end.
#   openbao.sh <cluster> check-key | show <app> <name> | rotate <app> <name> | set <app> <name> | snapshot | restore <file> | rewrap
#   openbao.sh <cluster> bao <arguments>      any command of `bao`, as administrator
set -euo pipefail
cd "$(dirname "$0")"
usage() { sed -n 's/^#   //p' "$0" >&2; exit 2; }
fail() { echo "ERROR: $*" >&2; exit 1; }

[ $# -ge 2 ] || usage
cluster=$1 action=$2
shift 2
kubectl=(kubectl --kubeconfig "credentials/$cluster.kubeconfig")
[ -f "credentials/$cluster.kubeconfig" ] || fail "no credentials/$cluster.kubeconfig: make addons"

# bao <arguments>: as administrator. The Pod reads the token of the ServiceAccount as the first line, then the input of `bao`.
# shellcheck disable=SC2016
bao() {
  local jwt
  jwt=$("${kubectl[@]}" -n openbao create token openbao-admin --audience openbao --duration 10m)
  { echo "$jwt"; cat; } | "${kubectl[@]}" -n openbao exec -i openbao-0 -c openbao -- sh -c '
    read -r jwt
    BAO_TOKEN=$(printf %s "$jwt" | bao write -field=token auth/kubernetes/login role=openbao-admin jwt=-) || exit 1
    export BAO_TOKEN
    bao "$@"
    code=$?
    bao token revoke -self >/dev/null 2>&1
    exit $code' bao "$@"
}

# The one key of the environment has to be the one OpenBao is sealed with: another one would be ignored without a word, and missed on
# the day it is needed.
check_key() {
  local revision there
  : "${TF_VAR_openbao_unseal_key:?the unseal key of OpenBao (README.md, The secrets)}"
  revision=$(sed -n 's/^openbao_unseal_key_revision *= *\([0-9]*\).*/\1/p' "terraform/clusters/$cluster/platform/terraform.tfvars")
  there=$("${kubectl[@]}" -n openbao get secret openbao-unseal --ignore-not-found \
    -o "go-template={{ with .data }}{{ with index . \"${revision:-1}.key\" }}{{ . }}{{ end }}{{ end }}")
  [ -n "$there" ] || return 0
  [ "$(base64 -d <<<"$there" | sha256sum)" = "$(printf %s "$TF_VAR_openbao_unseal_key" | sha256sum)" ] ||
    fail "TF_VAR_openbao_unseal_key is not the key OpenBao of $cluster is sealed with. Another key: doc/runbooks/openbao.md of k8s-lab"
}

snapshot() {
  local directory=credentials/backup/$cluster file
  file=$directory/openbao-$(date -u +%Y%m%dT%H%M%SZ).snap
  umask 077
  mkdir -p "$directory"
  bao operator raft snapshot save /dev/stdout </dev/null >"$file.part"
  complete "$file.part"
  mv "$file.part" "$file"
  echo "== $file"
}

complete() {
  local names
  names=$(tar -tzf "$1") || fail "$1 is no snapshot"
  grep -qx state.bin <<<"$names" || fail "$1 is no snapshot"
}

restore() {
  complete "$1"
  bao operator raft snapshot restore -force /dev/stdin <"$1"
  # It seals and unseals itself on the way.
  for _ in $(seq 60); do
    if bao secrets list </dev/null 2>/dev/null | grep -q '^kv/'; then
      echo "== OpenBao holds what $1 held"
      return
    fi
    sleep 2
  done
  fail "OpenBao does not answer after the restore: kubectl -n openbao logs openbao-0 -c openbao"
}

field() { bao kv get -mount=kv "-field=$1" "$app/$name" </dev/null; }
# 0 when it is not there.
version() {
  local said
  if said=$(bao read -field=current_version "kv/metadata/$app/$name" </dev/null 2>&1); then
    echo "$said"
  elif [[ $said == *"No value found"* ]]; then
    echo 0
  else
    echo "$said" >&2
    return 1
  fi
}

# The Secrets of the namespace, made again from what OpenBao holds now.
refresh() {
  local object before
  for object in $("${kubectl[@]}" -n "$app" get externalsecrets -o name); do
    before=$("${kubectl[@]}" -n "$app" get "$object" -o 'jsonpath={.status.refreshTime}')
    # refreshTime counts seconds.
    [ "$(date -u +%Y-%m-%dT%H:%M:%SZ)" != "$before" ] || sleep 1
    "${kubectl[@]}" -n "$app" annotate --overwrite "$object" "k8s-lab/refresh=$(date +%s.%N)" >/dev/null
    for _ in $(seq 60); do
      [ "$("${kubectl[@]}" -n "$app" get "$object" -o 'jsonpath={.status.refreshTime}')" = "$before" ] || continue 2
      sleep 1
    done
    fail "$object of $app is not made again: kubectl -n $app describe $object"
  done
}

named() {
  if [ $# -ne 2 ] || [ -z "$1" ] || [ -z "$2" ]; then
    fail "APP=<namespace> NAME=<name>, as in helm-values-openbao-config.yaml"
  fi
  app=$1 name=$2
}

case $action in
  check-key) check_key ;;
  show)
    named "$@"
    field value
    echo
    ;;
  rotate)
    named "$@"
    [ "$app/$name" != grafana/secret-key ] || fail "with another secret-key Grafana cannot read what it has encrypted in its database"
    policy=$(field policy) || fail "$app/$name is not there, or was not generated: make secret-set"
    cas=$(version)
    bao write sys/workflows/execute/generate "secret=$app/$name" "policy=$policy" "cas=$cas" </dev/null >/dev/null
    refresh
    echo "== $app/$name is another one. What is left to do: README.md, The secrets"
    snapshot
    ;;
  set)
    named "$@"
    cas=$(version)
    if [ -t 0 ]; then echo "The value, then Ctrl-D twice:" >&2; fi
    value=$(cat)
    [ -n "$value" ] || fail "the value comes from the standard input, and there was none"
    printf %s "$value" | bao kv put -mount=kv "-cas=$cas" "$app/$name" value=- "created=$(date -u +%Y-%m-%dT%H:%M:%SZ)" >/dev/null
    refresh
    echo "== $app/$name is set"
    snapshot
    ;;
  snapshot) snapshot ;;
  restore)
    if [ $# -ne 1 ] || [ ! -f "$1" ]; then fail "FILE=credentials/backup/$cluster/openbao-….snap"; fi
    restore "$1"
    ;;
  rewrap)
    bao write -force sys/rotate/root </dev/null >/dev/null
    echo "== what OpenBao holds is under the new unseal key"
    snapshot
    ;;
  bao) bao "$@" ;;
  *) usage ;;
esac
