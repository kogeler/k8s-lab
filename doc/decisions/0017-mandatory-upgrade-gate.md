# 0017. Upgrades pass a mandatory gate; a broken cluster is repaired first

Status: Accepted, 2026-12-24

## Context

Kubernetes has no way back: a control plane is not downgraded, and a rollout that starts on a
cluster with a lost etcd member, a full Ceph or a disruption budget that allows no eviction
hangs half-way or loses data. An upgrade that returns before the nodes have changed leaves its
checks to a second command someone has to remember. A check that can be skipped is skipped on
the day it would have mattered.

## Decision

- Every change of a cluster's Kubernetes version or node templates passes
  [`tools/cluster_upgrade.py`](../../tools/cluster_upgrade.py), before and after. Module
  `workload_cluster` runs it around its two releases, role `management_cluster` around those of
  `mgmt-1`. There is no input, flag or variable that skips it.
- **Before**, with nothing changed yet: the version goes forward by at most one minor, CAPN has
  its image, every installed add-on's `kubeVersion` includes it; Cluster API has converged;
  `cluster-doctor` finds the platform healthy and records what is ready; the add-ons' gates
  pass; etcd is saved to the runner, its checksum verified. The snapshot comes through a
  port-forward to an etcd member with a certificate issued for that one connection from the
  cluster's etcd CA on `mgmt-1`: no shell on a node, no Pod, no tool besides `openssl`.
- **After**: the new templates have reached the control plane and every group (a rollout that
  has not begun looks finished), Cluster API has converged, every node runs the version and no
  old machine is left, what was recorded is there again, the gates pass. A failure fails the
  apply, and the next apply checks again.
- The platform blocks, applications do not: nodes, `kube-system`, the CNI, MetalLB, Rook, budgets
  without an eviction, APIs the next minor version removes, lost volumes, Ceph's health. A
  workload that was broken before is compared with nothing; otherwise one failed experiment
  would block every upgrade, for good.
- Broken clusters are repaired, then upgraded. By itself: a MachineHealthCheck replaces a
  worker or control-plane machine whose node is not Ready for 15 minutes, but only when it is
  the only one of its group, so that a host reboot replaces nothing; groups with a host disk
  have none. By another apply: a stuck rollout whose templates are corrected, allowed while the
  version stays, a rollout is really under way, etcd has quorum and Ceph is `HEALTH_OK` or
  `HEALTH_WARN`. By hand: everything in
  [repair-cluster.md](../runbooks/repair-cluster.md), which each finding names.
- What a cluster is created with stays: a change of the node type, the CNI, the network or the
  Pod and Service CIDRs of a live cluster is refused. A worker group leaves the Cluster before the
  class loses it, and not while it holds an OSD.
- A gate that passed is good for one attempt. Terraform remembers a finished step also when
  the apply broke off before anything changed, so the Cluster carries a digest of the change
  and the number of the attempt that brought it there; until it does, every plan has the gate
  in it again.
- No confirmed data may be lost; interruptions are measured and not judged.

## Consequences

- An apply that changes the version or a template takes as long as the rollout. It can be
  interrupted: the rollout goes on, and the next apply waits for it again.
- An upgrade needs the add-ons' gates to pass before it, so a cluster that is only slow to
  answer is not upgraded either.
- The etcd snapshots hold every Secret of a cluster. They pile up in `backup_dir`; nothing
  deletes them.
- Rolling back is a restore from the snapshot, not a command of this gate
  ([backup-restore.md](../runbooks/backup-restore.md)).
