#!/usr/bin/env bash
# kernel.sh <name>: the kernel of the test VM, the newest one of tests/kernels/<name>.yml. A new VM
# takes it once, like its size, and remembers name and release: a run that wants another kernel, or
# finds another one running, stops here.
set -euo pipefail

name=$1
here=$(cd "$(dirname "$0")" && pwd)
tests=$(cd "$here/../.." && pwd)
values=$tests/kernels/$name.yml
mark=/etc/k8slab-kernel
on_vm() { ssh -n -F "$here/.vagrant/ssh-config" host "$@"; }

[ -f "$values" ] || { echo "ERROR: K8SLAB_KERNEL=$name: no $values" >&2; exit 1; }

have=$(on_vm "cat $mark 2>/dev/null || true")
if [ -z "$have" ]; then
  # Every test VM is `host` to Ansible: the shared SSH connection is named after the address, as
  # Molecule does, or a second run would end up in this VM.
  MOLECULE_PROJECT_DIRECTORY=$tests ANSIBLE_PIPELINING=1 ANSIBLE_SSH_CONTROL_PATH='%(directory)s/%%h-%%p-%%r' \
    "${ANSIBLE_PLAY:-ansible-playbook}" -i "$tests/inventory/hosts.yml" -e "@$values" "$here/kernel.yml"
  on_vm "echo $name \$(uname -r) | sudo tee $mark >/dev/null"
  have=$(on_vm "cat $mark")
else
  # Not installed here: a reboot between two scenarios would be part of the second one.
  package=$(sed -n 's/^  package: *//p' "$values")
  newer=$(on_vm "sudo apt-get -qq update; apt-get --simulate install $package" | sed -n "s/^Inst $package .*(\([^ ]*\) .*/\1/p")
  if [ -n "$newer" ]; then echo "== $package $newer is out: 'make vm-destroy' first to test it"; fi
fi

running=$(on_vm uname -r)
if [ "$have" != "$name $running" ]; then
  echo "ERROR: wanted kernel '$name'; the test VM was made with '$have' and runs $running. 'make vm-destroy' first." >&2
  exit 1
fi
echo "== the test VM runs kernel $running"
