# Changelog

All notable changes to `k8s-lab` are documented in this file.

Format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/);
versioning follows [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

Each tagged release on GitHub is created **only after** the matching
section below is merged into `main`; the release body is a verbatim
copy of the section here (no rewriting, no expansion).

---

## [Unreleased]

### Added

- **Virtual machines as nodes** of a workload cluster (`node_type`), the control
  plane included, next to unprivileged containers; sizes for every node
  (`cpu`, `memory_gib`, `disk_gib`), limits on `mgmt-1`'s nodes.
- **Cilium** as the CNI of clusters of virtual machines (`cni`), in place of
  kube-proxy; Gate B in a chart of its own (`cni-gate`), the same for every CNI, with
  a NetworkPolicy check.
- **Worker groups** (`worker_groups`): machines of one size, one MachineDeployment
  each, optionally with a disk of the host.
- **Ceph** through Rook on such disks (`ceph`): block volumes and S3 buckets that
  survive the replacement of nodes, and Gate C. The virtual machines write to these disks past the
  host's page cache (`io.cache=none`), so a power cut takes nothing Ceph has confirmed.
- **SSD or HDD** (`lxd_pool.media`, `host_disk_media` of a worker group, both `ssd` by default):
  virtual machines are told what their disks are on, and Ceph chooses its settings by it.
- **Slow disks** (`lxd_pool.slow_disk_tuning`, off by default, also for a live pool): etcd and the controllers of
  the control planes wait longer before they elect another leader, the bitmap of a mirrored pool is written
  less often, and role `lxd` waits until a new mirror is in sync.
- **Limits on disk space**: every node, load balancer and the bootstrap instance has a root disk of
  a fixed size (`disk_gib`, now of containers too; `management_cluster_controlplane_disk_gib`,
  `management_cluster_worker_disk_gib`), and a plan that takes the sum of all clusters above
  `lxd_pool.max_size_gib` is refused. `k8s-lab-pool status` on the host shows consumption per cluster.
  Storage nodes delete unused images at 60 %.
- **The upgrade gate** (`tools/cluster_upgrade.py`, chart `cluster-doctor`), before and
  after every change of a Kubernetes version or node template, for workload clusters
  and `mgmt-1`: version, image and add-on support, convergence, platform health, the
  add-ons' gates, a verified etcd snapshot on the runner; afterwards everything that
  was healthy is healthy. It cannot be switched off, a pass is good for one attempt, and
  what a cluster keeps for life (node type, CNI, network, CIDRs) is refused to change.
- **Health checks**: a single broken worker or control-plane machine is replaced after
  15 minutes; a host reboot replaces nothing.
- **Hosts their owner has prepared**: with `lxd_flow_control_snap` and
  `lxd_flow_control_bridge` off, role `lxd` works with the LXD, bridge and volume
  group it finds; a preflight checks the LXD release, the bridge and the internal
  subnets.
- **Host ports into a cluster** (`ingress_proxy`, `metallb.pool.internalRangeV4`), off by
  default.
- Runbooks *Repair a cluster* and *Ceph*; `K8SLAB_VM_PREFIX` and
  `K8SLAB_CEPH_DISKS` for the harness.
- **`examples/example-a`**: a complete deployment repository for one server (Ansible, Terraform,
  `Makefile`), with `mgmt-1` in containers and a cluster of virtual machines with Calico and Ceph;
  `make example-up` runs it on the test VM.
- Virtual machines give memory they free back to the host.

### Changed

- **The root disks of all nodes are in one LVM thin pool**, which role `lxd` makes in a volume group of
  the owner's (`lxd_pool`, in place of a btrfs pool on a device of its own): linear, striped, `raid1` or `raid10` on named
  devices, growing on demand up to a maximum. Incompatible: LXD cannot change the driver of a pool, so
  clusters are created anew. LXD uses the host's LVM (`lvm.external=true`); hosts need kernel 5.19.
- **Clusters are isolated from each other and from the host**: every workload cluster has an
  internal network of its own (`k8s_lab_cluster_networks`, the required `cluster.network`),
  only its API server answers `mgmt-1`, and its nodes reach no address of the host. It cannot be switched off. New common variables
  `k8s_lab_internal_network_name` and `k8s_lab_cluster_networks`.
- **Pods of different nodes reach each other without a tunnel**, with Calico and with
  Cilium: routes over the internal network, the full MTU. VXLAN is an option
  (`pod_routing` of module `workload_addons`, `management_cluster_pod_routing`). Gate B also checks that Pods see each other's own address.
- **A new external IPv6 prefix replaces no machine**: no template and no kube-proxy
  setting names it, nor any input or the handoff.
- **`eth1` serves VIPs and NodePorts only**; the API server, etcd, the kubelet and every
  other port of a node are closed on it, and the addresses of Pods and Services do not
  answer a neighbour there. NodePorts answer on every address of a node.
- **Module `workload_cluster`**: inputs `management` (the handoff), `cluster` with
  `control_plane` and `worker_groups`, and the required `backup_dir`; an apply that
  changes the version or a template returns when the rollout is over and checked.
- **LXD's API listens on every address of the host**; the host's firewall decides who
  reaches it. New common variables `k8s_lab_internal_ipv4_address` and
  `k8s_lab_storage_pool_name`.
- An add-on root stops while the cluster's API does not answer, instead of planning to
  create every release again.
- `helm rollback` of a class release is no longer a documented way: it passes by the gate.

- **One Molecule scenario per property** in place of `e2e-local`: `management`, `workload-lxc`,
  `workload-vm`, `routing`, `isolation`, `day2`, `ceph`, `upgrade`, `upgrade-ceph`, `repair`, `reboot`,
  `substrate-prepared`, `pool`, `storage`; `make test-<scenario>`, `make test-all`. The test clusters share one pair of
  Terraform roots.
- **CI runs every scenario a GitHub Actions runner has room for**, in parallel jobs, each on a
  runner of its own.
- **Nodes no longer upgrade their own packages**: new ones come with a new node image.

### Fixed

- systemd-networkd deleted the routes Calico had set whenever it configured `eth0` again.
- Pods had no IPv6 between nodes after `pod_routing` of a live cluster with Calico went to `tunnel`.
- Calico could take the nodes' external IPv6 address for its tunnels; it uses the
  kubelet's addresses.
- LXD 6.10.2 and 6.10.3, which create no container from CAPN's images
  (canonical/lxd#19692), are refused by the preflight; the reference values take
  `6/candidate` until 6.10.4 is stable.

## [2.0.0] — 2026-11-16

Kubernetes clusters on one Debian or Ubuntu host, managed by
Cluster API, with unprivileged LXC system containers as nodes.

### Added

- **Roles**: `host`, `lxd`, `bootstrap`, `clusterctl`, `capn_identity` and
  `management_cluster`, in one house style, with every input declared in
  `meta/argument_specs.yml`. Every role decides from the live state whether it
  has work to do, so a playbook derived from the reference
  `tests/playbooks/management.yml` is safe to run any number of times on a
  live host.
- **Common variables** `k8s_lab_*` as a contract (`doc/variable-contract.md`),
  checked by `make check`.
- **The flow**: a transient k3s bootstrap cluster, the Cluster API providers
  and CAPN through `clusterctl` (init, upgrade, never downgrade), the CAPN
  identity (one-run rotation, a Secret per namespace), `mgmt-1` through Helm,
  the pivot, `mgmt-1` managing itself and its own releases, the bootstrap
  cluster removed; `handoff.json` for the Terraform roots.
- **Charts**: `capi-cluster-class` (one ClusterClass per cluster, templates
  named after a hash of their spec, the node bootstrap), `capi-workload-cluster`
  (the Cluster, the API publication through an LXD proxy device, the
  convergence check), `cni-calico` and `cni-calico-config` (Gate B), `metallb`
  and `metallb-config` (Gate A); strict value schemas.
- **Terraform**: modules `workload_cluster` and `workload_addons` (with
  `modules/access`), applied from two roots per workload cluster; plan-mode
  tests with mocked providers.
- **Network**: `eth0` internal and dual-stack with the only default route;
  `eth1` external IPv6, where replies to what arrives leave the way they came
  (connection marks in each node's own namespace); NodePorts on the external
  prefix only; no rule in the host's firewall.
- **Lifecycle**: `mgmt.kubeconfig` rebuilt on every run; control-plane
  certificates for 1095 days, rolled 60 days before they expire; the CAPN
  certificate for 1825 days; LXD's automatic refreshes held; 168-hour leases on
  the internal network.
- **Tests**: Molecule scenarios `substrate`, `bootstrap` and `e2e-local` on a
  Debian 13 VM (Vagrant + libvirt), `gha` in GitHub Actions only; `make check`
  (lint, the variable contract, the generated reference, Terraform tests,
  kubeconform, docs checks, `mkdocs build --strict`).
- **Docs**: architecture, local quickstart, deployment, runbooks drilled on
  the harness (each says what was not exercised), troubleshooting, decision
  records, development; role, Terraform,
  chart and version reference generated from the code; `ROADMAP.md`.
- **Versions**: Kubernetes v1.37.0, Cluster API v1.14.4, CAPN v0.9.1, Calico
  v3.33.1, MetalLB 0.16.2, k3s v1.37.2+k3s1, LXD `6/stable`; Python tools in
  `uv.lock`, Ansible collections in `ansible/requirements.lock.yml`, binaries
  in `.tool-versions`.

---

[2.0.0]: https://github.com/kogeler/k8s-lab/releases/tag/v2.0.0
