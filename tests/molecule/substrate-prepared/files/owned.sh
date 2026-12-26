#!/bin/sh
# What the owner of a prepared host made: files, the bridge, volumes, the LXD snap.
set -eu
sha256sum /etc/systemd/network/2*-owner-*
stat -c %i "/sys/class/net/$1"
cat "/sys/class/net/$1/ifindex" "/sys/class/net/$1/address"
lvs --noheadings -o lv_uuid,lv_size "$2/keep"
# The disk that is not the pool's: the owner's volume and nothing else.
pvs --noheadings -o pv_uuid,pv_used "$(readlink -f "$3")"
snap list lxd | awk 'NR == 2 { print $1, $3, $4, $6 }'
