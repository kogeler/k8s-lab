# 0020. The nodes' root disks are volumes of one LVM thin pool

Status: Accepted, 2026-12-25

## Context

Every node, load balancer and the bootstrap instance has a root disk on the host, and `mgmt-1`'s
etcd is on one of them. In a shared file system a container's root is a directory: nothing keeps
one cluster from filling the disk under all others, and the kubelet of every node reports the
whole file system as its own. LXD advises against btrfs, whose quotas could limit a directory, for
virtual machines: their images are rewritten in place and fragment. A host has a few SSDs, and what the
nodes write there (images, logs, `emptyDir`) is worth no more than a rebuild, but losing it all at
once with one SSD takes down every cluster.

## Decision

- One LVM thin pool holds every root disk, of containers and of virtual machines. A disk is a volume
  of its own with a hard size (`disk_gib`); blocks are taken when they are written and come back when
  data is deleted: containers mount with `discard`, virtual machines run `fstrim.timer`.
- The volume group and its physical volumes are the owner's. Role `lxd` makes the pool in the
  group (`lxd_pool`), tags it, and touches nothing without that tag. LXD gets the pool, not the
  group: driver `lvm` with `lvm.thinpool_name`.
- The pool may be a mirror (`raid1`, `raid10`), data and metadata alike, on named devices on
  different disks. SSD and HDD do not mix in one pool;
  `media` says which it is, for the virtual machines, which cannot see it.
- What helps slow disks is a switch of its own, `slow_disk_tuning`, off by default and not part of `media`:
  whether a pool keeps up with etcd is seen on the machine, not told by the kind of its disks. It can be
  turned on later: patient leader elections in every cluster, larger regions in the mirror's bitmap, and a
  new mirror is in sync before a cluster is built on it.
- It starts small and grows while it fills, up to `max_size_gib`. LVM extends a pool by itself,
  but on any device of the group and without a limit, and its hook for another program is one per host. So a
  service of the project (`k8s-lab-pool watch`) extends this pool, on its devices, up to its maximum;
  an LVM profile on the pool turns LVM's own extension off for it, whatever the host's `lvm.conf` says.
- **The pool cannot run full.** The limit of a cluster is the sum of its disks: every node, one more
  per group and for the control plane while they roll, the load balancer. It is recorded on the
  Cluster (`k8s-lab.io/disk-gib`), and the gate ([0017](0017-mandatory-upgrade-gate.md)) refuses, in
  the plan, whatever takes the sum of all clusters above `max_size_gib` less 20 GiB for images. For the
  maximum itself there must be room on the devices when the pool is made. There is no other quota.
- Storage nodes delete unused images at 60 % of their disk, not at the kubelet's 85 %: Ceph warns
  while less than 30 % is free under a monitor, and the gate wants no warning.
- LXD uses the host's LVM (`snap set lxd lvm.external=true`), not the one in its snap: two versions
  with two configurations would work on one group, and the snap's switches monitoring off.

## Consequences

- A cluster that fills its disks harms itself. Scenario `storage` shows it, and a disk of the mirror
  that fails under three clusters.
- `max_size_gib` is reserved in the group without being used: smaller disks are how more clusters fit.
- One LXD pool per volume group: LXD names volumes after instances and images, not after its pool.
- A live pool keeps its type, devices, stripes and chunk size, and does not shrink. Another layout is
  another pool and new clusters.
- While a physical volume of the group is missing, LVM changes nothing in the group: the pool does not
  grow and no node is created until the owner has replaced or removed it ([host-and-lxd.md](../runbooks/host-and-lxd.md#a-disk-of-the-node-pool)).
- LVM keeps no spare for the pool's metadata: it would lie on any device of the group. The metadata is
  mirrored with the data instead.
- Overlayfs, containerd's layers, needs kernel 5.19 on the id-mapped root of an unprivileged container.
