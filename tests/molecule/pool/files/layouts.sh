#!/usr/bin/env bash
# Every layout: made, asked for again, changed as far as a live pool changes; and what is refused.
# shellcheck source-path=SCRIPTDIR
. "$(dirname "$0")/common.sh"
disks 6 6G
vgcreate --yes --quiet $vg "${loops[@]:0:5}" >/dev/null
two=$(join "${loops[@]:0:2}") four=$(join "${loops[@]:0:4}")
unchanged='"changed": \[\]'

expect "no such volume group" "there is no volume group vg-none" check vg=vg-none "devices=$two"
expect "a disk that is not the group's" "is not a physical volume of $vg" check "devices=${loops[5]}"
expect "a mirror of one disk" "raid1 needs at least 2" check type=raid1 "devices=${loops[0]}"
expect "raid10 on three disks" "an even number of devices, at least 4" check type=raid10 "devices=$(join "${loops[@]:0:3}")"
expect "one disk twice" "names one device twice" check type=raid1 "devices=${loops[0]},${loops[0]}"
expect "a mirror larger than its disks" "cannot hold lxd_pool.max_size_gib 6 as raid1" check type=raid1 "devices=$two" max_size_gib=6
expect "the same size without a mirror" "$unchanged" check type=striped "devices=$two" max_size_gib=6
kind "${loops[1]}" 1
expect "an SSD and an HDD" "mixes SSD and HDD" check type=raid1 "devices=$two"
kind "${loops[0]}" 1
expect "HDDs only: allowed, with a warning" "the pool is on hard disks.*slow control planes\"\]" check type=raid1 media=hdd "devices=$two"
expect "HDDs called SSDs" "media is ssd, but the host takes its devices for hard disks" check type=raid1 "devices=$two"
kind "${loops[0]}" 0
kind "${loops[1]}" 0
expect "SSDs called HDDs" "media is hdd, but the host takes its devices for SSDs" check type=raid1 media=hdd "devices=$two"
expect "no other medium" "media 'tape' is not ssd or hdd" check media=tape "devices=$two"

# Two partitions of one disk hold no two copies.
truncate --size=8G "$here/disk-parts"
printf 'label: gpt\nsize=3G\nsize=3G\n' | sfdisk --quiet "$here/disk-parts"
parts=$(losetup --find --show --partscan "$here/disk-parts")
loops+=("$parts")
udevadm settle
vgextend --yes --quiet $vg "${parts}p1" "${parts}p2" >/dev/null
expect "a mirror on two partitions of one disk" "not on disks of their own" check type=raid1 "devices=${parts}p1,${parts}p2" max_size_gib=2
vgreduce --quiet $vg "${parts}p1" "${parts}p2" >/dev/null

lvcreate --yes --quiet --size 100M --name mine $vg "${loops[4]}" >/dev/null
expect "a volume of the owner's with the pool's name" "mine exists and is not this project's" apply name=mine "devices=$two"

regions() { lvs --all --noheadings --separator ' ' --options lv_name,segtype,region_size $vg | awk '$1 ~ /_t(data|meta)\]$/ && $2 ~ /^raid/ {print $3}' | xargs; }
for type in linear striped raid1 raid10; do
  devices=$two
  if [ $type = raid10 ]; then devices=$four; fi
  pool=("name=nodes-$type" "type=$type" "devices=$devices")
  expect "$type: made" '"created"' apply "${pool[@]}"
  expect "$type: made once" "$unchanged" apply "${pool[@]}"
  other=linear
  if [ $type = linear ]; then other=striped; fi
  expect "$type: stays $type" "has type $type, which a live pool keeps" apply "name=nodes-$type" type=$other "devices=$devices"
  expect "$type: keeps its chunk size" "has chunk_size_kib 64, which a live pool keeps" apply "${pool[@]}" chunk_size_kib=128
  expect "$type: keeps its devices" "which a live pool keeps" apply "name=nodes-$type" "type=$type" "devices=$(join "${loops[@]:1:4}")"
  larger=("${pool[@]}" size_gib=2 max_size_gib=4 metadata_size_gib=1 when_full=error 'autoextend={"threshold":60,"percent":30}')
  expect "$type: larger, other growth" '"size 2 GiB", "metadata 1 GiB", "when_full", "settings"' apply "${larger[@]}"
  expect "$type: not smaller" "a pool does not shrink to 1" apply "${pool[@]}" size_gib=1 max_size_gib=4
  expect "$type: no maximum below its size" "max_size_gib 1 is above|below what the pool|is above max_size_gib" apply "${pool[@]}" size_gib=2 max_size_gib=1
  case $type in
    raid1 | raid10)
      [ "$(regions)" = "2.00m 2.00m" ] || fail "$type: the regions of the bitmaps are $(regions)"
      for _ in $(seq 60); do if [ "$(state mirror)" = "in sync" ]; then break; fi; sleep 1; done
      expect "$type: for slow disks, live" '"settings", "region size of nodes-.*_tdata", "region size of nodes-.*_tmeta"' apply "${larger[@]}" slow_disk_tuning=true
      expect "$type: for slow disks, once" "$unchanged" apply "${larger[@]}" slow_disk_tuning=true
      [ "$(regions) $(state slow_disk_tuning)" = "64.00m 64.00m True" ] || fail "$type: the regions of the bitmaps are $(regions)"
      expect "$type: and back" '"region size of' apply "${larger[@]}" ;;
    *) expect "$type: no mirror, nothing to do for slow disks" '"changed": \["settings"\]' apply "${larger[@]}" slow_disk_tuning=true ;;
  esac
  if [ "$(state type)" != $type ] || [ "$(state size_gib)" != 2.0 ]; then fail "$type: status says $(state type), $(state size_gib) GiB"; fi
  [ "$(pvs --noheadings --options lv_name "${loops[4]}" | xargs)" = mine ] || fail "$type: something is on a disk the pool does not name"
  python3 "$here/tool.py" remove >/dev/null
  rm /run/k8slab-pool-test/pool.json
done
[ "$(lvs --noheadings --options lv_name $vg | xargs)" = mine ] || fail "removing the pools left or took something: $(lvs $vg)"
