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

- **The platform of `examples/example-a` alerts.** vmalert evaluates 53 rules on nodes, Pods, volumes, the control plane, Ceph and every part of the
  platform; Alertmanager groups what they find, mutes what another alert explains, and sends it. The receiver is a stand-in, the logs in Loki;
  [ALERTING.md](examples/example-a/ALERTING.md) has the lines for Telegram.
- A place for the owner's rules, `alerts/custom/`, in the format of Prometheus; `alerts_disabled` leaves out one of the example's. An application may bring a
  `VMRule` of its own.
- The source of every rule, or that it is our own, in `ALERTING.md`.
- Input `alerting_replicas`: two of vmalert and of Alertmanager on different nodes.
- Metrics of MetalLB's controller and speakers in that platform.
- Suite `example-a`: the example deployed on a new VM, its platform verified, all of it once more without a change. Its VM stays, with
  the deployment, until `make suites-destroy SUITE=example-a`.
- `make tools` shows the programs the harness runs, `make generate` writes every generated page.

### Changed

- The volumes of that platform add up to 88 GiB, with one of 1 GiB for Alertmanager (`storage.alerts`).
- **The harness and the example run as plain `make` and choose their programs themselves**, by the paths in `.tool-paths` (copy
  `.tool-paths.example`), not by the caller's `PATH`. A version that is not the one of `.tool-versions` stops the run; `uv run` and an activated environment are
  no longer needed. The parameters of a target are taken from the command line of `make` only. In a repository of its own the example needs a
  `.tool-paths` too.

---

## [3.3.0] — 2026-12-31

### Added

- **OpenBao makes every password of the platform of `examples/example-a`** and External Secrets hands them to the applications. The owner gives
  one key, `TF_VAR_openbao_unseal_key`; no password is in an input, the state, a Helm release or a log.
- Targets `secret-show`, `secret-rotate`, `secret-set`, `openbao-snapshot` and `openbao-restore` in the example, whose `platform` ends with a
  snapshot in `credentials/backup/`. [Runbook](doc/runbooks/openbao.md) for a lost volume, a cluster made again, a first set-up that broke off and
  another unseal key.
- An example of an application of Argo CD that takes its secrets from OpenBao, in the README of `examples/example-a`.

### Changed

- **The platform of `examples/example-a` needs OpenTofu 1.11** and takes no `argocd_admin_password` and no `grafana_admin_password`.
- **VictoriaMetrics of that platform runs through its operator**: the volumes of the metrics grow with their size in `terraform.tfvars`, and an
  application may bring a `VMPodScrape` or another scrape object of its own instead of annotations.

### Fixed

- **The metrics of an API server no longer vanish from the platform of `examples/example-a`** when they grow above 16 MiB, vmagent's default limit.

---

## [3.2.0] — 2026-12-29

### Added

- **OpenTofu next to Terraform.** The modules run with both: `make check` tests them with each, and suite
  `workload-lxc` creates, checks and destroys its cluster with OpenTofu and an encrypted state.
  `TERRAFORM=tofu` chooses it for the other targets of the harness.
- **A runbook for the [encrypted state](doc/runbooks/state-encryption.md)**: a passphrase from a secret manager
  such as SOPS, encrypting a state that exists, another passphrase, the way back to Terraform.
- **A platform in `examples/example-a`**, a root of its own with an encrypted state, easy to leave out: a public and an
  internal Traefik, cert-manager with a CA of the cluster's own, Argo CD, Grafana on PostgreSQL (CloudNativePG),
  VictoriaMetrics with vmagent and exporters, Loki on Ceph's S3 with Alloy. Every namespace is closed but for a list of who
  talks to whom.
- **Its internal services open from the LAN and a VPN**, on one port of the host and with that CA; they need no DNS and no internet.
- `make -C tests/examples verify` checks the platform on the local test host, `watch` shows which service answers while nodes are replaced.

### Changed

- **`examples/example-a` is deployed with OpenTofu**, its state and saved plans encrypted with a passphrase from
  `TF_VAR_state_passphrase`. Its lock files are OpenTofu's.
- **The node pool of `examples/example-a` is a RAID 10 on four SSDs**, next to Ceph's volumes on the same SSDs, without
  the settings for slow disks. `make example-up` gives its test VM the same four disks.
- **The disks of the local test VMs are in a libvirt pool of their own**, `k8slab`, on btrfs without copy-on-write.
- **A local test VM gives memory back to the machine**, its page cache and that of the machines in it included, and is refused when the machine has no room for
  it next to the VMs that run. The one of `make example-up` has 60 GiB.
- **`ingress_proxy` needs no `listen_address`**: the ports of the host listen on `0.0.0.0` by default, as the API does.

### Fixed

- **Ceph warns of clocks that differ only above 0.25 s**, not 0.05: every node asks a time server by itself, and a busy line was
  enough for a warning that stops an upgrade at the gate.
- **A new workload cluster with Calico or Ceph no longer fails now and then on `calico_crds` or `rook_crds`**: `kubectl
  wait` ended with an error when it saw a CRD in the moment it was made.

## [3.1.0] — 2026-12-28

### Added

- **The local test VM runs the newest [DKC kernel](https://github.com/kogeler/dkc-linux)**, which
  follows mainline closely. CI stays on Ubuntu runners with their own kernel.
- **Test suites** (`tests/suites.yml`): `make test-suite` and `make test-all JOBS=<n>` run them side by
  side, each on a VM of its own; CI takes its jobs from the same file.
- Every verify asks the cluster DNS and a Service from Pods, on one node and between two.
- **The host's sysctls are an input** of role `host`, `host_sysctls`; `{}` leaves them to the host's owner.
  The role refuses a host where one is lower than the nodes need.

### Changed

- **Images of Docker Hub come from its mirrors first**, `mirror.gcr.io` and `public.ecr.aws`: its limit of pulls
  per address held deployments up. Those of k3s and Rook come from the projects' own registries. The node
  templates change, so existing nodes are replaced.

### Fixed

- **A deployment on kernels from 7.3.11 on** (6.18.71 of the long-term series) stopped at `mgmt-1`: Pods
  of the bootstrap cluster reached neither its DNS nor a Service whose Pod is on their node.
- **A new cluster's API sometimes never answered**: its load balancer had taken the external address of
  the first control-plane node, where no API listens. It now finds the nodes by name.
- **Role `lxd` failed on a new host** when something else, such as monitoring, asked LXD first, and its next
  run left LXD with the LVM of its snap instead of the host's.

## [3.0.0] — 2026-12-26

Ready for a server of one's own: virtual machines, Ceph, isolated clusters and upgrades behind
a gate. **Incompatible**: node disks move to LVM, so clusters are created anew.

### Added

- **Virtual machines** as nodes of a workload cluster, next to containers; sizes per node and
  **worker groups**.
- **Cilium** for clusters of virtual machines; Calico stays the default.
- **Ceph** through Rook on disks of the host: block volumes and S3 buckets that survive the
  replacement of nodes and a power cut.
- **The upgrade gate**: checks and an etcd snapshot before every change of a version or node
  template, the same checks after it. It cannot be switched off.
- **Health checks** that replace a single broken machine; a runbook to repair a cluster.
- **Hosts prepared by their owner**: role `lxd` works with the LXD and bridge it finds.
- **Host ports into a cluster**, off by default.
- **[`examples/example-a`](https://github.com/kogeler/k8s-lab/tree/main/examples/example-a)**: a complete deployment of one server, to copy.

### Changed

- **Node disks are in one LVM thin pool** (`lxd_pool`) in a volume group of the owner's, mirrored
  or not, growing on demand; every node has a disk of a fixed size, and what does not fit is
  refused in the plan. Settings for hard disks. Hosts need kernel 5.19.
- **Clusters are isolated** from each other and from the host, each in a network of its own; only
  the API server of a workload cluster answers `mgmt-1`.
- **Pods reach other nodes without a tunnel**; VXLAN is an option.
- **`eth1` serves VIPs and NodePorts only**; another external IPv6 prefix replaces no machine.
- **LXD's API listens on every address of the host**: its firewall decides who reaches it.
- **Module `workload_cluster`** has new inputs: `management`, `cluster`, `backup_dir`.
- **Tests**: one scenario per property; CI runs those that fit a runner in parallel.

### Fixed

- Routes of Calico that systemd-networkd deleted whenever it configured `eth0` again.
- LXD 6.10.2 and 6.10.3, which cannot create the nodes (canonical/lxd#19692), are refused; use
  6.10.4 (`6/candidate` until it is stable).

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

[3.3.0]: https://github.com/kogeler/k8s-lab/releases/tag/v3.3.0
[3.2.0]: https://github.com/kogeler/k8s-lab/releases/tag/v3.2.0
[3.1.0]: https://github.com/kogeler/k8s-lab/releases/tag/v3.1.0
[3.0.0]: https://github.com/kogeler/k8s-lab/releases/tag/v3.0.0
[2.0.0]: https://github.com/kogeler/k8s-lab/releases/tag/v2.0.0
