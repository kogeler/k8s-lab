# 0018. Ceph through Rook on host disks of single-machine worker groups

Status: Accepted, 2026-12-24

## Context

Workloads need block volumes and S3 that survive the replacement of nodes, and every upgrade
replaces every node. A node's root disk goes with the machine, so storage has to live on
something that does not: a disk of the host. Containers cannot map RBD devices or own a disk
without privileges.

## Decision

- Ceph is an option of a workload cluster of virtual machines (`ceph` of `workload_addons`),
  with at least three control-plane nodes and three worker groups that have a `host_disk`: a
  block device of the LXD host, normally one logical volume per group on SSDs of their own.
  The host's owner creates the volumes and names them in `lxd_disk_sources`. A restricted
  project opens host paths only below an allowed directory and follows no link out of it, as
  a volume's path is; so role `lxd` makes device nodes of the named volumes in
  `/dev/k8s-lab`, at every boot before LXD starts, and allows that directory: nothing else
  of the host can be attached.
- The virtual machine writes to its disk directly (`io.cache=none`). LXD's own choice for such a
  device is `unsafe`: the host's page cache, the guest's flushes ignored. All copies are on one
  host, so a power cut would take confirmed writes from all of them at once.
- A virtual machine cannot see what a disk is on and takes it for a rotating one. The group says
  it (`host_disk_media`, `ssd` by default), a udev rule in the machine sets it, and Ceph chooses the
  OSD's class and its settings by that.
- Such a group is one machine and rolls with `maxSurge: 0`: the old machine is gone before the
  new one starts, and the disk moves with the group, not with the node's name. No health check
  replaces it.
- Rook finds the disks by their device name inside the machine, on whatever nodes there are. Its
  disruption budgets let one storage node go at a time, and a drain waits for them without a
  limit, also when every group rolls at once.
- An OSD follows its disk, a monitor its node's successor. Rook ties both to a node's name:
  the OSD of a node that is gone waits for good, a monitor for timeouts of up to half an hour,
  and no further storage node drains. A small Deployment of the chart
  ([`daemon_follower.py`](../../charts/rook-cluster/files/daemon_follower.py)) gives them the
  one Ready node of the same group that is free, everywhere Rook itself would write it: Rook restarts
  an OSD whose Deployment differs, and that may meet the next node's drain. It patches and never deletes, so the
  disruption budgets count the daemon as down until it is up again; a monitor, which starts
  empty, moves only while all others are in the quorum.
- Volumes leave a node before it goes, and Ceph's CSI controller detaches them. When all groups roll
  at once every storage node is closed to new Pods, so the controller may run on the control plane
  too: elsewhere it would wait for a node that waits for it.
- Storage nodes drain one after the other, and not by Rook's budgets alone: Rook takes a down OSD
  out of the count after a minute if Ceph calls its data clean, and Ceph said so from old data while
  its manager daemon, gone with the same node, had no successor yet. A Pod on every node with an OSD
  ([`drain_guard.py`](../../charts/rook-cluster/files/drain_guard.py)) is Ready while that OSD is, one
  may be missing, and a MachineDrainRule evicts it before all else.
  OpenShift guards etcd the same way. Cluster API has no such order of its own: it counts nodes, not
  OSDs, and rolls all groups at once when a template changes. A controller on `mgmt-1` with a
  pre-drain hook would do it too, with more to run and to break.
- Two nodes that drain at once could each hold what the other waits for, an OSD's turn and a
  monitor's. A MachineDrainRule lets monitors go last on every node, so the turns are taken in
  one order.
- What keeps the data is not an input: monitor count, budgets, three copies on three hosts, the disk
  filter are fixed by the chart's schema.
- Two releases, `rook-operator` and `rook-cluster`: the second needs the first one's CRDs. Three
  copies on three nodes; StorageClass `ceph-block` (the default) and `ceph-bucket`; no CephFS.
  Gate C proves both paths. The node image's kernel (6.8) knows only the older type of CSI
  keys; Ceph's three warnings about them are silenced by the chart, no others.
- Deleting the cluster deletes its data: `rook-cluster` is uninstalled without waiting for
  volumes, and no disk is wiped. The next cluster does not take a disk that still holds an OSD;
  its owner wipes it ([ceph.md](../runbooks/ceph.md)).

## Consequences

- A monitor keeps its data on the node's root disk: it is lost with the machine and copied from
  the others, during which the next node with a monitor waits.
- One host stays one failure domain. Replication covers a node or a disk, not the host.
- One volume in two clusters is not detected by anything: each cluster needs its own.
- Memory: Ceph reserves 3 to 4 GiB of a storage node with the sizes of the example (an OSD 2, a monitor and a
  manager 0.5 each). It takes less while there is little data, 0.4 to 0.8 GiB with 10 GiB of it under five minutes
  of reading, and an OSD fills its caches up to its 2 GiB as the data grow: count with what is reserved.
