# Deploy on a host

A deployment lives in a repository of its own — the *consumer repository* —
that holds what is specific to one host: the inventory, the variables, the
playbook, the Terraform roots with their state backend. This repository
provides the roles, charts and modules it uses, pinned to a release.

## The host

- x86_64, Debian 13 or newer, or Ubuntu 22.04 or newer with kernel 5.19 or newer (on 22.04:
  `linux-generic-hwe-22.04`); role `host` checks this. Reachable over SSH by a user with sudo; swap off.
- Sysctls no lower than [these](#sysctls); role `host` sets them unless you do.
- Memory for every node of every cluster. A container uses what it needs, about
  1 GiB at rest, up to its limit (4 GiB by default); so does a virtual machine, which gives
  memory it frees back to the host within seconds (QEMU's free page reporting), though its page
  cache counts as used. Plan for the sum of the limits under load. `mgmt-1` (1 + 2) and one workload cluster of containers (3 + 2)
  fit in 16 GiB; a cluster of virtual machines with Ceph wants 60 GiB.
- For virtual machines: `/dev/kvm`.
- An LVM volume group. Role `lxd` makes one thin pool in it for the root disks of all nodes
  (`lxd_pool`); the group and its physical volumes stay yours, the role creates and extends neither. etcd of
  every cluster is on the pool, so SSDs are better; on hard disks set `media: hdd` and expect slower
  control planes; if etcd cannot keep up, `slow_disk_tuning: true` ([host-and-lxd.md](runbooks/host-and-lxd.md#the-node-pool)); a pool on two disks is a mirror with `type: raid1`, on four a
  `raid10`, faster and as safe.
  `max_size_gib` must be free on each device the pool names (for a mirror on both, for a `raid10` of four half of it on each), though the pool
  starts smaller: it holds the sum of all node disks
  ([how to count](runbooks/workload-clusters.md#disks)).
- For Ceph: three or more logical volumes or disks, one per storage node, each on a disk of its
  own. A linear volume pinned to its SSD, not a mirror: Ceph makes the copies (`lvcreate --size 500G
  --name ceph-a <vg> /dev/disk/by-id/<ssd>`). It may be in the same volume group, on other disks than the node pool or on SSDs next to
  it: then the two share their speed, and one failed disk is a copy lost in both ([ceph.md](runbooks/ceph.md)).
- An uplink interface to the external network, other than the interface of
  the default route: it becomes a port of the bridge `br-ext6` and loses its
  own addresses. Role `lxd` enables systemd-networkd and hands it the uplink:
  take the uplink out of ifupdown, NetworkManager or netplan first. Or a bridge
  you made yourself ([below](#a-host-that-is-already-set-up)).
- On that network, a router that advertises an IPv6 prefix (the external
  prefix) and reserved ranges in it for every cluster's MetalLB VIPs.
- IPv4 and IPv6 of the host's own on its default-route interface: the nodes'
  egress leaves through it, NAT'ed by LXD. Role `host` enables IPv6
  forwarding, which makes the kernel ignore router advertisements: an IPv6
  default route learned from them needs `IPv6AcceptRA=yes` in the interface's
  systemd-networkd file, `accept_ra=2`, or a static route.
- Subnets no route of the host overlaps: `10.77.0.0/24` and `fd42:77:1::/64`
  for `mgmt-1`, or others in `k8s_lab_internal_ipv4_address` and
  `lxd_network_ipv6_address`, and a pair for each workload cluster in
  `k8s_lab_cluster_networks`
  (role `lxd` refuses an overlap).
- Outbound HTTPS, without a proxy, to the snap store, `dl.k8s.io`,
  `github.com`, `images.lxd.canonical.com`, `images.linuxcontainers.org` and
  the image registries the nodes pull from (`registry.k8s.io`, `quay.io`,
  `ghcr.io`, `docker.io`). Docker Hub limits the pulls of an address, so every node asks
  `mirror.gcr.io` and `public.ecr.aws` for its images first, and Docker Hub when neither gives them.
- A host firewall, if any, that leaves LXD's table alone and accepts the
  forwarded traffic of every internal bridge and `br-ext6` by interface name (Pod addresses
  cross the internal bridges as well as the nodes')
  ([architecture](architecture.md#network)). Role `host` loads `br_netfilter`:
  from then on the frames of **every** bridge of the host pass its forward
  chains, those of bridges that have nothing to do with the lab included.
- That firewall admits only trusted addresses to LXD's API port: it listens on
  every address of the host (`8443`, or the port your listener already had).
- From the workload clusters' bridges (`k8s_lab_cluster_networks`) it lets into the host only
  DNS (53) and DHCP (67, 547) and ICMPv6. The ACLs of role `lxd` close the addresses the host
  has when the playbook runs; the firewall also covers one that comes later.
- The external segment is shared by all clusters: router advertisements and neighbour
  discovery on it reach every node.

### Sysctls

| Sysctl of the host | At least | For |
|---|---|---|
| `net.ipv4.ip_forward` | `1` | the nodes' networks |
| `net.ipv6.conf.all.forwarding` | `1` | the same, IPv6 |
| `fs.inotify.max_user_instances` | `1024` | kubelet, containerd and the Pods of all nodes in containers |
| `fs.inotify.max_user_watches` | `1048576` | the same |

Role `host` sets exactly these values by default, also where the host has a higher one. Other values go into its input
`host_sysctls`; `host_sysctls: {}` leaves all of them to you, for instance to a role of yours that manages the host's
sysctls. Whoever sets them, the role stops before it changes anything if one is too low.

The kernel counts the inotify use of all LXD containers of the host together, as root's. If the host runs
other containers than the lab's, add what they need.

### A host that is already set up

With LXD and the external bridge in place, the roles leave both alone:

| Input | Value |
|---|---|
| `host_sysctls` | `{}`, if you set the [sysctls](#sysctls) yourself |
| `lxd_flow_control_snap`, `lxd_flow_control_bridge` | `false` |
| `lxd_bridge_name` | your bridge: no address of the host on it, `MulticastSnooping=no`, the external network behind one of its ports |
| `lxd_pool` | your volume group, and which of its devices the node pool may use |
| `lxd_disk_sources` | the devices for Ceph, if any: `{ceph-a: /dev/<vg>/<lv>, …}`; a worker group names one as its `host_disk` |

LXD must be 6.10.4 or later: 6.10.2 and 6.10.3 create no node from CAPN's images,
and the role refuses them. It must use the host's LVM: `snap set lxd lvm.external=true`, then
`systemctl reload snap.lxd.daemon`, which restarts no instance. The snap's channel, its refreshes and the systemd-networkd
files stay yours. Of the daemon's settings the role changes one: a listener on a
single address becomes one on every address, on the same port. Before you refresh
the snap, run `make test-substrate-prepared` with the same release (the scenario's
`harness_owner_lxd_channel`).

## The runner

The machine that runs Ansible and Terraform: the binaries in
[`.tool-versions`](../.tool-versions) (Terraform or OpenTofu, Helm, kubectl), Ansible and
the Kubernetes Python client at the versions in [`uv.lock`](../uv.lock), and
the collections at the versions in
[`ansible/requirements.lock.yml`](../ansible/requirements.lock.yml)
(`ansible-galaxy collection install --no-deps -r ansible/requirements.lock.yml -p <dir>`).
The `Makefile` of the example sees to all of it but the programs themselves: it takes those at the paths in `.tool-paths`, not what the
shell finds, and stops when a version is another one ([how](development.md#running-anything)).
It also needs `bash`, `python3` and `openssl` (the upgrade gate). The runner reaches
the host by SSH, the published API servers on `k8s_lab_lxd_host_address`,
`images.linuxcontainers.org` (the gate asks whether CAPN has an image) and the Helm
chart repositories: `docs.tigera.io`, `metallb.github.io`, `helm.cilium.io`,
`charts.rook.io`, `ceph.github.io`.

## The consumer repository

[`examples/example-a`](../examples/example-a/README.md) is one, complete: `mgmt-1` in containers, a
workload cluster of virtual machines with Calico and Ceph, and on it ingress, certificates, OpenBao, Argo CD, metrics, logs and
Grafana; one volume group on four SSDs, which the node pool and Ceph share. Copy the directory and
follow its README: which values are the host's, and which lines take the roles, charts and modules
from a release of this repository instead of the checkout the example is in.

```text
example-a/
├── Makefile                     deps, check, host, cluster, addons, platform, destroy
├── ansible/ansible.cfg          roles_path = <checkout>/ansible/roles
├── ansible/collections/requirements.yml
├── ansible/inventory/hosts.yml  the host, in a group the playbook targets
├── ansible/inventory/group_vars/all.yml   every k8s_lab_* variable and the required role inputs
├── ansible/playbooks/management.yml       derived from tests/playbooks/management.yml
├── terraform/clusters/<name>/{cluster,addons}/   two Terraform roots per workload cluster
├── terraform/clusters/<name>/platform/   optional: what services on it need
└── credentials/                 kubeconfigs, handoff.json, etcd snapshots; not in Git
```

`<checkout>` is a full clone of this repository at a release tag: role `management_cluster`
installs the charts from its `charts/`. The Terraform roots take the modules from a git source at
the same tag.

**The playbook** is the reference playbook with its own `hosts:`. It is safe to
run any number of times: every role decides from the live state whether it
has work to do; on a running deployment it neither re-creates the bootstrap
cluster nor restarts a node. It is
[`tests/playbooks/management.yml`](../tests/playbooks/management.yml), shown
here in full on the documentation site:

```yaml
--8<-- "tests/playbooks/management.yml"
```

**The variables.** Every common variable is required and is described in the
[variable contract](variable-contract.md); three role inputs describe the host:
`lxd_uplink_interface`, `lxd_pool` and
`management_cluster_metallb_vip_range_v6`. The reference values below are the
local lab's, in
[`tests/playbooks/group_vars/all.yml`](../tests/playbooks/group_vars/all.yml):
replace the three role inputs (they describe the lab's VM) and the last
section's two values (`k8s_lab_lxd_host_address`, `k8s_lab_artifacts_dir`).

```yaml
--8<-- "tests/playbooks/group_vars/all.yml"
```

`k8s_lab_api_listen_address` is where the bootstrap cluster's and `mgmt-1`'s
API servers listen on the host; `0.0.0.0` publishes them on every IPv4
address. A workload cluster's API server listens on its module's
`api_proxy.listenAddress`, `0.0.0.0` unless the cluster root sets it
(`api_proxy = { listenAddress = "<address>" }` in its module block). On a host
with a public address, either set an internal address in both places and
make `k8s_lab_lxd_host_address` that address (every kubeconfig points
there), or filter the published ports on the host: `16443` (the bootstrap
cluster, during the first run) and `20000`–`29999` (`mgmt-1` and every
workload cluster, unless a root sets `api_proxy.port`). The roles add no
firewall rule.

## Run

```bash
ansible-playbook -i inventory/hosts.yml playbooks/management.yml
```

The first run takes 10–20 minutes. Its last plays check the result: the
convergence check, `mgmt-1`'s health, Gate B and Gate A. Afterwards the runner holds
`<k8s_lab_artifacts_dir>/mgmt.kubeconfig` and `handoff.json`, both mode 0600.

```bash
kubectl --kubeconfig <k8s_lab_artifacts_dir>/mgmt.kubeconfig get clusters -A
```

## A workload cluster

Each workload cluster is a pair of Terraform roots like those of
[`lab-a` in the example](../examples/example-a/README.md): `cluster/` (the class and Cluster releases
on `mgmt-1`) and `addons/` (the CNI, MetalLB, Ceph and the checks, on the new cluster). In a copy:

- point each `source` at this repository's modules at a release tag
  (`git::https://github.com/kogeler/k8s-lab.git//terraform/modules/workload_cluster?ref=<tag>`);
- decide on Terraform or OpenTofu and on a state backend for each root. The add-on root's state holds the
  cluster's admin kubeconfig: OpenTofu encrypts it, as in the example, with a passphrase from the
  environment or from a secret manager such as SOPS ([state-encryption.md](runbooks/state-encryption.md)).
  With Terraform the backend has to protect it;
- to run Terraform on another machine, copy `handoff.json` and `mgmt.kubeconfig` there; the path in
  the handoff is the one on the machine that ran Ansible, so the roots name the kubeconfig themselves;
- `backup_dir` of the module is a directory on the machine that runs
  Terraform for the etcd snapshots taken before upgrades. They hold every Secret of
  the cluster;
- set the cluster's values in each `terraform.tfvars`: the name, the
  Kubernetes version, its `network` (one of `k8s_lab_cluster_networks` that no
  other cluster uses), the node type and CNI, the sizes and worker groups, the
  CIDRs, and a VIP range of its own. A cluster outside `k8s_lab_cluster_namespace` has another
  `cluster_namespace` in `management` and in `namespace` of module `access` (a
  namespace with a CAPN identity, [capn-identity.md](runbooks/capn-identity.md)).

```bash
terraform -chdir=terraform/clusters/<name>/cluster init && terraform -chdir=terraform/clusters/<name>/cluster apply
terraform -chdir=terraform/clusters/<name>/addons init && terraform -chdir=terraform/clusters/<name>/addons apply
```

(`tofu` in place of `terraform` with OpenTofu.) For example, virtual machines with Cilium and three storage nodes:

```hcl
# cluster/terraform.tfvars
cluster = {
  name               = "lab"
  kubernetes_version = "v1.36.4"
  network            = "capi-lab"
  node_type          = "virtual-machine"
  cni                = "cilium"
  control_plane      = { count = 3, cpu = 2, memory_gib = 4, disk_gib = 20 }
  worker_groups = {
    storage-a = { cpu = 6, memory_gib = 16, disk_gib = 60, host_disk = "ceph-a" }
    storage-b = { cpu = 6, memory_gib = 16, disk_gib = 60, host_disk = "ceph-b" }
    storage-c = { cpu = 6, memory_gib = 16, disk_gib = 60, host_disk = "ceph-c" }
  }
  pod_cidrs     = ["10.245.0.0/16", "fd42:78:2::/56"]
  service_cidrs = ["10.96.0.0/16", "fd42:77:3::/112"]
}

# addons/terraform.tfvars
name    = "lab"
metallb = { pool = { rangeV6 = "<first>-<last>" } }
ceph    = { enabled = true }
```

Without external IPv6 for its clients, a cluster can be reached through ports of
the host: `ingress_proxy` in the cluster root (listen address, ports, an internal
target address) and `metallb.pool.internalRangeV4` in the add-on root, for a
Service that asks for that address
([workload-clusters.md](runbooks/workload-clusters.md#host-ports-into-a-cluster)). The example opens its
internal services that way ([README](../examples/example-a/README.md#internal-and-public-services)).

The add-on apply returns when the cluster has converged and every gate has
passed. Its kubeconfig:
`terraform -chdir=terraform/clusters/<name>/addons output -raw kubeconfig`.

The module interfaces are in the [Terraform reference](reference/terraform.md);
every input of the roles in the [role reference](reference/roles.md).

## Day 2

Upgrades, scaling, rotation, backups, reboots and teardown:
[runbooks](runbooks/README.md).
