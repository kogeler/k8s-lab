#!/usr/bin/env bash
# The libvirt storage pool of the test VMs, made once and kept. On btrfs without copy-on-write (libvirt sets the attribute on
# its directory, new files inherit it): the disks of a VM are written in place, not in a new place each time, neither
# compressed nor with checksums. A snapshot of that file system still costs one copy of what is written after it.
# Usage: tests/vagrant/debian13/pool.sh <name> <directory>
set -euo pipefail
name=$1 directory=$2
virsh=(virsh --quiet -c qemu:///system)

if ! "${virsh[@]}" pool-info "$name" >/dev/null 2>&1; then
  parent=$(dirname "$directory")
  cow=''
  if [ "$(stat --file-system --format %T "$parent")" = btrfs ]; then cow="<features><cow state='no'/></features>"; fi
  "${virsh[@]}" pool-define /dev/stdin <<XML
<pool type='dir'>
  <name>$name</name>
  $cow
  <target><path>$directory</path><permissions><mode>0711</mode></permissions></target>
</pool>
XML
  "${virsh[@]}" pool-build "$name"
  "${virsh[@]}" pool-autostart "$name"
fi
state=$("${virsh[@]}" pool-info "$name")
if ! grep -q '^State: *running' <<<"$state"; then "${virsh[@]}" pool-start "$name"; fi
