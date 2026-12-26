# Ceph: state, replaced nodes, disks

## When to use

A workload cluster with `ceph = { enabled = true }`
([0018](../decisions/0018-ceph-on-host-disks.md)). Its storage nodes are the
worker groups with a `host_disk`.

## Preconditions

`KC` is the cluster's kubeconfig. Ceph's own commands run in the toolbox:

```bash
ceph() { kubectl --kubeconfig $KC -n rook-ceph exec deploy/rook-ceph-tools -- ceph "$@"; }
```

## Prepare the disks

One block device per storage node, each on a disk of its own, at least 100 GB,
without a filesystem; normally a logical volume (host):

```bash
lvcreate -L 200G -n ceph-a <volume group on the first SSD>
```

Give each a name in `lxd_disk_sources` (role `lxd`) and run `<playbook>`:

```yaml
lxd_disk_sources:
  ceph-a: /dev/ssd1/ceph-a
  ceph-b: /dev/ssd2/ceph-b
  ceph-c: /dev/ssd3/ceph-c
```

A worker group's `host_disk` is such a name; `host_disk_media` says what it is on, `ssd` (the
default) or `hdd`: Ceph chooses the OSD's class and settings by it (`ceph osd tree`). Two clusters must never use the same
one: nothing notices it, and both lose their data.

What is fixed (`ceph.values` cannot change it, the chart's schema refuses): three
monitors and two managers on nodes of their own, Rook's disruption budgets, at least three
copies on three hosts for every pool, the disks Rook takes, no wiping.

## State

```bash
ceph status
ceph health detail
ceph osd tree
kubectl --kubeconfig $KC -n rook-ceph get cephcluster,pods -o wide
```

`HEALTH_OK` is what upgrades require. The chart silences three warnings,
`AUTH_INSECURE_CLIENT_KEY_TYPE`, `AUTH_INSECURE_KEYS_ALLOWED` and
`AUTH_INSECURE_KEYS_CREATABLE`: the CSI driver's keys must be of the older type
until the node image has a kernel 7.0 or newer. A warning that needs no action is silenced
by its code: `ceph health mute <code> [<duration>]`.

## Replace a storage node

A storage node is never replaced by itself. When its machine is broken for good:

1. `ceph status`: the two others are up, no placement group is `down`.
2. Delete its Machine. The new one gets the same disk; `daemon-follower` moves the
   OSD and a monitor to it (`kubectl -n rook-ceph logs deploy/rook-cluster-daemon-follower`).
   Until then the next storage node does not drain.

   ```bash
   kubectl --kubeconfig $MGMT -n $NS delete machine <name>
   ```

   An OSD that stays `Pending` although the new node is Ready (the follower names it
   and says `none yet`: the group was renamed, or has two nodes):

   ```bash
   kubectl --kubeconfig $KC -n rook-ceph patch deployment rook-ceph-osd-<n> --type merge \
     -p '{"spec": {"template": {"spec": {"nodeSelector": {"kubernetes.io/hostname": "<new node>"}}}}}'
   ```

3. Wait for `HEALTH_OK`. The node that is gone may stay in `ceph osd tree` as an
   empty host; `ceph osd crush rm <old node>` removes it.

An upgrade that replaces storage nodes can meet Rook in the middle of its work on the
OSDs: it then waits 20 minutes for the node that is gone (`kubectl -n rook-ceph get
cephcluster` shows `Progressing`, the operator's log `waiting... 2 of 3 OSD prepare jobs`),
starts again and is done. Gate C waits that long. A `rook-ceph-osd-prepare` Pod of the gone
node may stay `Pending`; delete it.

## Replace a disk

The disk under a volume of Ceph has failed: its OSD is down, `ceph status` is `HEALTH_WARN`, the data
is served from the other copies. The gate lets no template change now, and none is needed: the volume gets
its successor under the old name, and the node a new machine.

1. Which OSD, node and volume (`<volume>` is the group's `host_disk`):

   ```bash
   ceph osd tree
   kubectl --kubeconfig $KC -n rook-ceph get pods -l app=rook-ceph-osd -o wide
   ```

2. The OSD leaves Ceph. First, or it would follow to the new node:

   ```bash
   ceph osd out osd.<n>
   kubectl --kubeconfig $KC -n rook-ceph delete deployment rook-ceph-osd-<n>
   ceph osd purge <n> --yes-i-really-mean-it
   ```

   With four storage nodes wait here until `ceph status` shows all placement groups `active+clean`: Ceph
   makes the third copy on the node that is free. With three there is none, and the group stays at two
   copies until the new disk is in: go on at once.

3. The node and the volume group let go of the disk (host, as root; `<project>` is `k8s_lab_project_name`).
   While a disk of the group is missing, LVM changes nothing in it, the node pool included:

   ```bash
   lxc config device remove --project <project> <node> ceph
   lvremove <vg>/<volume>
   vgreduce --removemissing <vg>
   ```

4. The new disk, with a volume of the old name:

   ```bash
   pvcreate /dev/disk/by-id/<new disk>
   vgextend <vg> /dev/disk/by-id/<new disk>
   lvcreate --extents 100%PVS --name <volume> <vg> /dev/disk/by-id/<new disk>
   ```

   A used disk is emptied before ([below](#before-a-new-cluster-on-the-same-disks)).

5. Run `<playbook>`: it puts the new volume into `/dev/k8s-lab`.
6. Another machine, which starts with the empty volume; Rook makes an OSD on it and Ceph fills it:

   ```bash
   kubectl --kubeconfig $MGMT -n $NS delete machine <node>
   ```

7. The dead OSD crashed, and Ceph warns of a crash for two weeks. `ceph crash ls` names only that OSD:

   ```bash
   ceph crash archive-all
   ceph osd crush rm <old node>
   ```

8. Wait for `HEALTH_OK`.

## Before a new cluster on the same disks

Deleting a cluster wipes nothing, and a new cluster does not take a disk with an
OSD of another one: its `rook-ceph-osd-prepare` Pods say so, and Ceph stays without
OSDs. When the old data is not needed (host, as root). The start alone is not enough: Ceph
keeps copies of an OSD's label at 1, 10, 100 and 1000 GiB.

```bash
disk=/dev/<vg>/<lv>
wipefs -a $disk
dd if=/dev/zero of=$disk bs=1M count=100 oflag=direct
for gib in 1 10 100 1000; do
  if [ $((gib << 30)) -lt "$(blockdev --getsize64 $disk)" ]; then
    dd if=/dev/zero of=$disk bs=1M seek=$((gib * 1024)) count=1 oflag=direct
  fi
done
```

## Verify

`ceph status` shows `HEALTH_OK`, three monitors in quorum, three OSDs `up` and `in`;
Gate C passes:
`helm test rook-cluster -n rook-ceph --kubeconfig $KC --timeout 30m`.

## Rollback

Not applicable.

## Tested

2026-12-25, harness (30 GiB volumes on virtual disks of their own, virtual machines of 6 GiB).

- Four storage nodes replaced by one change of their template, a volume attached on each: one after the
  other in about 15 minutes, never two OSDs down, none of 2373 confirmed records lost; the application with its
  data on Ceph was away for 15 s at most.
- A disk replaced as above, three storage nodes, under load: the disk was pulled, its OSD was down within
  seconds, the gate refused a change of the template, none of 2125 confirmed records was lost, 15 s at most without an
  answer. `HEALTH_OK` 4 minutes after the new machine in one run, 22 in another.
- A new cluster on used volumes: Rook skips them (`belonging to a different ceph cluster`); after wiping the start
  alone it still does, after the wipe above it takes them.
- An OSD moved by hand with the patch above: up after 35 s.

Not exercised: real SSDs, a disk that fails slowly instead of at once.
