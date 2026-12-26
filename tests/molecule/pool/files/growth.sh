#!/usr/bin/env bash
# A container and a virtual machine write into a mirror that starts too small for them: it grows
# on its two disks and stops at its maximum; what they delete comes back; a disk fails under
# them and another takes its place.
# shellcheck source-path=SCRIPTDIR
. "$(dirname "$0")/common.sh"
disks 4 16G
# The disk that will fail: a device the test can break. Not from the first sector on, or LVM
# would find one physical volume on two devices.
sectors=$(($(blockdev --getsz "${loops[1]}") - 2048))
dmsetup create k8slab-test-disk --table "0 $sectors linear ${loops[1]} 2048"
bad=/dev/mapper/k8slab-test-disk
vgcreate --yes --quiet $vg "${loops[0]}" $bad "${loops[2]}" >/dev/null
# A pool of the owner's in the same group, nearly full: nobody's business but the owner's.
lvcreate --yes --quiet --type thin-pool --poolmetadataspare n --size 100M --name theirs $vg "${loops[2]}"
lvcreate --yes --quiet --thin --virtualsize 90M --name theirs-volume $vg/theirs
dd if=/dev/zero of=/dev/$vg/theirs-volume bs=1M count=88 oflag=direct status=none
owners() { lvs --noheadings --options lv_size,data_percent $vg/theirs; pvs --noheadings --options pv_used "${loops[2]}"; }
owned=$(owners)
settings=(type=raid1 size_gib=2 max_size_gib=12 'autoextend={"threshold":60,"percent":50}')
pool=("${settings[@]}" "devices=${loops[0]},$bad")
expect "a mirror of 2 GiB" '"created"' apply "${pool[@]}"
python3 -u "$here/tool.py" watch >"$here/watch.log" 2>&1 &
watcher=$!
trap 'kill $watcher 2>/dev/null || true; cleanup' EXIT

lxc storage create $storage lvm source=$vg lvm.thinpool_name=nodes lvm.vg.force_reuse=true </dev/null
expect "a second pool of LXD's in the group" "LXD's pool $storage is in $vg too" check "${pool[@]}" storage_pool=another
lxc launch images:debian/13 k8slab-test-container --storage $storage --device root,size=5GiB </dev/null
lxc launch images:debian/13 k8slab-test-vm --vm --storage $storage --device root,size=5GiB --config limits.memory=1GiB </dev/null
for _ in $(seq 60); do
  if lxc exec k8slab-test-vm -- true </dev/null 2>/dev/null; then break; fi
  sleep 2
done
pids() { for name in container vm; do lxc query "/1.0/instances/k8slab-test-$name/state" </dev/null | grep -o '"pid": [0-9]*'; done | xargs; }
before=$(pids)

for name in container vm; do
  lxc exec k8slab-test-$name -- sh -c 'dd if=/dev/urandom of=/var/fill bs=1M count=3000 oflag=direct 2>/dev/null && sync' </dev/null &
done
wait %2 %3
for _ in $(seq 30); do
  if grep -q "has its largest size" "$here/watch.log"; then break; fi
  sleep 1
done
cat "$here/watch.log"
[ "$(state size_gib)" = 12.0 ] || fail "the pool has $(state size_gib) GiB, not its maximum"
grep -q "extended from 2.0 to" "$here/watch.log" || fail "the service did not extend the pool"
grep -q "WARNING: the node pool has its largest size" "$here/watch.log" || fail "no warning at the maximum"
[ "$(pids)" = "$before" ] || fail "an instance was restarted: $before, now $(pids)"
[ "$(owners)" = "$owned" ] || fail "the owner's pool or the disk it is on changed: $owned; now $(owners)"
expect "a pool that grew is no change" '"changed": \[\]' apply "${pool[@]}"

used=$(state used_gib)
lxc exec k8slab-test-container -- sh -c 'rm /var/fill && sync' </dev/null
sleep 15
after_container=$(state used_gib)
# What fstrim.timer runs once a week.
lxc exec k8slab-test-vm -- sh -c 'rm /var/fill && sync && systemctl is-enabled fstrim.timer && systemctl start fstrim.service' </dev/null
sleep 5
after_vm=$(state used_gib)
echo "used: $used GiB, without the container's file $after_container, without the VM's $after_vm"
python3 -c 'import sys; a, b, c = map(float, sys.argv[1:]); sys.exit(not (a - b > 2.5 and b - c > 2.5))' "$used" "$after_container" "$after_vm" \
  || fail "deleted data still takes space in the pool"

dmsetup suspend k8slab-test-disk
dmsetup load k8slab-test-disk --table "0 $sectors error"
dmsetup resume k8slab-test-disk
for name in container vm; do
  lxc exec k8slab-test-$name -- sh -c 'dd if=/dev/urandom of=/var/after bs=1M count=100 oflag=direct 2>/dev/null && sync && sha256sum /var/after > /var/after.sum' </dev/null
done
[[ "$(state mirror)" == degraded* ]] || fail "a disk is gone, status says: $(state mirror)"
expect "a mirror with a disk gone is not reconfigured" "REFUSED" apply "${pool[@]}"
echo "mirror: $(state mirror)"
# LVM changes nothing in a group with a disk missing: the service must say so.
threshold() { sed -i "s/\"threshold\": [0-9]*/\"threshold\": $1/" /run/k8slab-pool-test/pool.json; }
threshold 10
sleep 4
threshold 60
grep "WARNING: the node pool cannot be extended: .*missing" "$here/watch.log" || fail "no warning that the pool cannot grow: $(cat "$here/watch.log")"

# doc/runbooks/host-and-lxd.md, "A disk of the node pool".
new=${loops[3]}
pvcreate --yes --quiet "$new"
vgextend --yes --quiet $vg "$new"
lvconvert --yes --quiet --repair $vg/nodes_tdata "$new"
lvconvert --yes --quiet --repair $vg/nodes_tmeta "$new"
vgreduce --removemissing $vg
expect "the new disk in the settings" '"changed": \["settings"\]' apply "${settings[@]}" "devices=${loops[0]},$new"
for _ in $(seq 60); do
  if [ "$(state mirror)" = "in sync" ]; then break; fi
  sleep 1
done
[ "$(state mirror)" = "in sync" ] || fail "the mirror is $(state mirror)"
for name in container vm; do lxc exec k8slab-test-$name -- sha256sum --check /var/after.sum </dev/null; done
[ "$(pids)" = "$before" ] || fail "an instance was restarted: $before, now $(pids)"

# The metadata grow by the same rule: a new pool's are at 10 % already.
before_metadata=$(state metadata_gib)
threshold 10
for _ in $(seq 20); do
  if grep -q "metadata .* extended by" "$here/watch.log"; then break; fi
  sleep 1
done
threshold 60
grep "metadata .* extended by" "$here/watch.log" || fail "the metadata did not grow from $before_metadata GiB"
[[ "$(state mirror)" != degraded* ]] || fail "the mirror is $(state mirror)"

# For slow disks, under the running instances: at once or, while the mirror still copies, by the service.
sed -i 's/"slow_disk_tuning": false/"slow_disk_tuning": true/' /run/k8slab-pool-test/pool.json
for _ in $(seq 60); do
  if [ "$(grep -c 'region size of nodes_t.*: 64 MiB' "$here/watch.log")" = 2 ]; then break; fi
  sleep 1
done
[ "$(grep -c 'region size of nodes_t.*: 64 MiB' "$here/watch.log")" = 2 ] || fail "the service did not change the bitmap: $(cat "$here/watch.log")"
for name in container vm; do lxc exec k8slab-test-$name -- sha256sum --check /var/after.sum </dev/null; done
