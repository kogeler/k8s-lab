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

A worker group's `host_disk` is such a name. Two clusters must never use the same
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

Remove its OSD first (`ceph osd out osd.<n>`, wait until `ceph osd safe-to-destroy
osd.<n>` agrees, then Rook's documentation, *Ceph OSD Management*), then give the
group another `host_disk`: its machine is replaced.

## Before a new cluster on the same disks

Deleting a cluster wipes nothing, and a new cluster does not take a disk with an
OSD of another one: its `rook-ceph-osd-prepare` Pods say so, and Ceph stays without
OSDs. When the old data is not needed (host):

```bash
wipefs -a /dev/<vg>/<lv>
dd if=/dev/zero of=/dev/<vg>/<lv> bs=1M count=100 oflag=direct
```

## Verify

`ceph status` shows `HEALTH_OK`, three monitors in quorum, three OSDs `up` and `in`;
Gate C passes:
`helm test rook-cluster -n rook-ceph --kubeconfig $KC --timeout 30m`.

## Rollback

Not applicable.

## Tested

2026-12-25, harness (three 30 GiB volumes on disks of their own, virtual machines of 6 GiB).
Every storage node replaced one after the other by an upgrade: the OSD was up on the new node
within a minute of its being Ready, without copying data; a monitor moved by hand was in the
quorum after 30 s; the next node drained once the placement groups were clean. Moving the OSD by hand
with the patch above: up after 35 s. The cluster destroyed with volumes in use: the cluster
root took under a minute, the disks were not touched. A new cluster on the same disks: Rook
skipped them (`belonging to a different ceph cluster`), their data unchanged. Not exercised:
replacing a disk, wiping one for the next cluster on a real SSD.
