# Roadmap

Work that is known and not done, with why it matters. Nothing here is
implemented; an item starts with an issue that agrees its design, and ends
with a decision record if it changes the architecture.

## Robustness found by the day-2 drills

- **Recovery from losing `mgmt-1` as a whole**, workload clusters still
  running: a new `mgmt-1`, `clusterctl move --from-directory` of the workload
  clusters' objects, re-adoption of their Helm releases. Outlined in
  [backup-restore.md](doc/runbooks/backup-restore.md), never exercised.
- **Scheduled backups** of `mgmt-1`'s etcd and its Cluster API objects instead
  of the manual runbook.
- **A Calico upgrade with its version wait in place**, and a MetalLB
  upgrade: not exercised yet for want of newer releases.
- **LXD back on `6/stable`** in the reference values and the harness, once it has
  6.10.4 (canonical/lxd#19692).
- **Backups of Ceph volumes off the host.** Three copies on one host survive a disk and a node, not
  the host.
- **Data in `backup_dir`** piles up: a retention that cannot delete the last good
  snapshot.
- **The variable-contract check per entry point.** It merges the inputs of a
  role's entry points, so an entry point that reads an input only another one
  declares passes; and it compares names, not an input's declared type with its
  default's.

## Upstream changes to adopt

- **`br_netfilter` leaves the kernel in 2027**, as new kernels say when they load it. Role `host` and
  the instances' profiles (`linux.kernel_modules`) load it, the files of virtual machine nodes set its sysctls,
  and the host's netfilter rules see frames inside LXD's bridges only with it. No cluster in containers needs
  it; what the others need has to be shown before it is dropped.
- **Cluster API v1.15** (planned for December 2026): ClusterClass takes
  inline templates next to template references, which could replace the
  content-hash template objects; `ClusterTopology` on by default.
- **Material for MkDocs ends on 2027-05-05.** Its successor Zensical (beta)
  reads `mkdocs.yml`; the site's hook (`scripts/docs_hooks.py`) is not
  supported there yet.
- **vagrant-libvirt** has had no release since 0.12.2 (2023); the harness
  depends on it.
- **Dependency updates** stay manual (no Renovate): verify each pin upstream.

## Features

- **A private node-image path.** CAPN's image server publishes only some
  Kubernetes patch releases and may stop; building images with CAPN's image
  builder and serving them from a private simplestreams server removes both
  limits.
- **An alternative bootstrap cluster** (kind or a plain k3s container) where an
  LXC instance is not wanted.
- **Labels and taints of worker groups**, and the version upgrade of one group at
  a time.
- **The platform of `examples/example-a`**: dashboards, backups of Grafana's database. It stays an
  example: the modules install no ingress controller and no observability stack.
- **Metrics of etcd** for the alerts of that platform (leader changes, slow disks, a lost member): etcd has to serve them on an address of the node, which
  is another template and a rollout of the control plane, and the port must stay closed from outside.
- **Virtual machines and Ceph in CI**: the hosted runners have neither the memory
  nor the disks.
- **Routed networks**: Pod IPv6 routed to the host instead of outgoing NAT
  (per-Pod traceability on the host); a BGP-routed external network with
  MetalLB in BGP mode instead of a router advertising one prefix.
- **HA assertions in the e2e verify**: replicas of every multi-replica
  component on different workers, one lease holder for leader-elected ones.
