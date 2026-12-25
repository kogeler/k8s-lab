#!/bin/sh
# What the owner of a prepared host made: files, the bridge, volumes, the LXD snap.
set -eu
sha256sum /etc/systemd/network/2*-owner-*
stat -c %i "/sys/class/net/$1"
cat "/sys/class/net/$1/ifindex" "/sys/class/net/$1/address"
lvs --noheadings -o vg_name,lv_name,lv_uuid,lv_size
snap list lxd | awk 'NR == 2 { print $1, $3, $4, $6 }'
