# Architecture

How a k8s-lab host is put together, how a deployment comes up, and who owns
what afterwards. Why each choice was made is in the
[decision records](decisions/README.md); the procedures are in the
[runbooks](runbooks/README.md).

## One host

Everything runs on one Debian or Ubuntu host. The host runs LXD (from its
snap) and nothing Kubernetes itself; every Kubernetes node is an instance in
one LXD project (`capi-lab` in the reference values): an **unprivileged LXC
system container**, or, for a workload cluster that asks for it, a **virtual
machine**. The host is the single failure domain.

| Cluster | What it is | Default size | Lifetime |
|---|---|---|---|
| bootstrap cluster | k3s in one container (the *bootstrap instance*); hosts Cluster API long enough to create `mgmt-1` | one node | removed after the pivot |
| `mgmt-1` | the *management cluster*: Cluster API and CAPN (the LXD infrastructure provider), managing itself and every workload cluster | 1 control-plane machine, 2 workers | the deployment's life |
| workload clusters | where workloads run; any number | 3 control-plane machines, 2 workers (`lab-default`) | created and removed with Terraform |

What the host carries for them (role `lxd`):

| Object | Purpose |
|---|---|
| bridge `br-ext6` (systemd-networkd), or one the host's owner made | the external network; the host's uplink is its port; every node's `eth1` |
| LXD network `capi-int` | the internal dual-stack network of `mgmt-1` and the bootstrap instance (IPv4 `10.77.0.0/24`, IPv6 `fd42:77:1::/64`), DHCP and NAT by LXD; their `eth0` |
| LXD networks of `k8s_lab_cluster_networks` | the same for each workload cluster, closed to every other cluster |
| storage pool `capi-fast` | an LVM thin pool the role makes in a volume group of the owner's (`lxd_pool`); every root disk is a volume of a fixed size in it, and all of them fit into its maximum ([0020](decisions/0020-node-disks-in-one-thin-pool.md)) |
| image registry `capn` | CAPN's image server (`https://images.linuxcontainers.org/capn`), the source of every node image |
| project `capi-lab` | restricted to unprivileged containers and plain virtual machines, the devices the nodes need, the host disks named in `lxd_disk_sources` (nodes in `/dev/k8s-lab`), and the registry `capn` |
| profiles `capi-*`, `capi-vm-*` | the settings a container node needs (nesting, `/dev/kmsg`, kernel modules, NICs); a virtual machine's NICs and network names |
| listener | the LXD API on every address of the host; CAPN reaches it on the internal gateway, authenticated by a client certificate restricted to the project |

The API server of `mgmt-1` and of every workload cluster is published on the
host by an LXD proxy device on the cluster's load-balancer instance (CAPN's
haproxy): port `20000 + (adler32 of the cluster name) mod 10000`, on
`k8s_lab_api_listen_address` for `mgmt-1` and on the module input
`api_proxy.listenAddress` for a workload cluster (`0.0.0.0` by default). The
bootstrap cluster's k3s API is a proxy device on the bootstrap instance itself:
port `16443` (`bootstrap_api_port`) on `k8s_lab_api_listen_address`. The runner
reaches every cluster there. The load balancer finds the control-plane nodes by name in
the DNS of the cluster's LXD network, which knows their `eth0` alone.

## How a deployment comes up

The reference playbook [`tests/playbooks/management.yml`](../tests/playbooks/management.yml)
is a flat list of the six roles; a deployment derives its own from it. Each
role decides from the live state whether it has work to do, so the same
playbook runs the first time and on every later day.

```text
host        packages, kernel modules, sysctls, pinned binaries in /opt/capi-lab/bin
lxd         snap, bridge (or the owner's), preflight, registry, project, pool, network, listener, profiles
state       absent | bootstrapping | self_hosted  (refuses when mgmt-1's nodes exist without a working kubeconfig)
bootstrap   bootstrap instance + k3s                              (nothing once self_hosted)
clusterctl  providers on the API that manages mgmt-1: init, upgrade, never downgrade
capn_identity  client certificate, LXD trust, Secret per namespace
management_cluster  mgmt-1 on that API: class + Cluster releases, kubeconfig,
                    Calico, MetalLB, the upgrade gate (convergence, health, Gate B, Gate A), handoff.json
clusterctl (pivot)  providers on mgmt-1, clusterctl move bootstrap -> mgmt-1
state, capn_identity, management_cluster   again, now on mgmt-1: its releases are re-adopted there
bootstrap (destroy)  the bootstrap instance is removed
----------------------------------------------------------------------------------------
Terraform, per workload cluster, on mgmt-1:  <root>/cluster, then <root>/addons
```

The pivot is not optional. Helm keeps a release's record in a Secret of the
cluster it is installed on, and `clusterctl move` moves Cluster API objects,
not Helm records. Only `mgmt-1` itself is ever created on the bootstrap
cluster; its releases are installed again on `mgmt-1` after the move, which
adopts the moved objects. Every workload cluster is created afterwards, on
`mgmt-1`, where its Helm records and its objects live together. After the
pivot the controllers run on `mgmt-1`'s nodes behind Calico instead of in k3s
behind flannel, so everything they reach (the LXD API, the load balancers)
goes through Calico's outgoing NAT before a workload cluster depends on it.

Terraform reads the management side from `handoff.json` in the runner's
artifacts directory: `lxd_host_address`, `cluster_namespace`,
`infrastructure_secret_name`, `mgmt_kubeconfig_path`, `storage_pool_name`, `node_disks_gib` (what the pool has for the disks of all clusters), `node_disks_media` (`ssd` or `hdd`), `slow_disk_tuning`,
`cluster_networks`, `vm_supported`.

## Who owns what

| Owner | Objects | Changed by |
|---|---|---|
| Ansible | the host, LXD, the bootstrap cluster, the providers, the CAPN identity, `mgmt-1` and its add-ons — for its whole life | the management playbook |
| Terraform | each workload cluster: its class and Cluster releases on `mgmt-1` (cluster root), its add-ons and checks (add-on root) | `terraform apply` of its two roots |
| Helm | every Kubernetes object the project creates, through the charts in `charts/` | — |

No operation on a cluster needs both tools; the network and the disks it takes from the
host are made before it. Kubernetes objects are never applied as raw
manifests, with two exceptions: the Cluster API providers and cert-manager,
which `clusterctl` installs and upgrades, and the CAPN identity Secrets and
their namespaces, which role `capn_identity` writes with a server-side apply so
that the key never lands in a Helm release record. Reads (`kubectl get`,
`kubectl wait`, `helm test`) are fine. Terraform modules hold no provider
blocks; the roots configure them. They run with Terraform and with OpenTofu, which can also encrypt the
state ([decision](decisions/0021-terraform-and-opentofu.md)).

## Clusters and templates

- **One ClusterClass per cluster**, named after it (`charts/capi-cluster-class`).
  Its templates are named `<cluster>-<kind>-<8 hex of the sha256 of the spec>`:
  a changed spec is a new object, an unchanged spec keeps its name. Cluster API
  replaces the machines of a template that changed; the old template is
  removed with the release revision that dropped it.
- **Worker groups**: machines of one size, one MachineDeployment and one machine
  template each, the label `node.cluster.x-k8s.io/group` on their nodes. A group
  can have a disk of the host, which outlives its single machine.
- **The Cluster** (`charts/capi-workload-cluster`) carries the version, the
  replica counts, the networks and the class revision
  (`k8s-lab.io/class-revision`). After every install and upgrade its hook Job
  publishes the API server and waits until it answers; it also opens the host
  ports of `ingress_proxy`, when a cluster has any.
- **Health checks**: Cluster API replaces a machine whose node is not Ready for
  15 minutes, if it is the only broken one of its group. After a host reboot all
  of them are, and none is replaced. Groups with a host disk have no check.
- **The node image** is CAPN's `capi:kubeadm/<version>` from
  `https://images.linuxcontainers.org/capn`; only some Kubernetes patch
  releases get one.
- **Certificates**: kubeadm issues control-plane certificates for 1095 days;
  Kubeadm Control Plane replaces a control-plane machine 60 days before its
  certificates expire ([runbook](runbooks/certificates.md)).

## Network

Every node has two interfaces:

| | `eth0` (internal, the cluster's own LXD bridge) | `eth1` (external, `br-ext6`) |
|---|---|---|
| Addresses | IPv4 from LXD's DHCP (leases 168 h); IPv6 by SLAAC from LXD's advertisements | IPv6 by SLAAC from the external router's advertisements |
| Routes | the main table's only default route | the advertised routes, in table 4200 only |
| Carries | kubelet node IP, control plane, Pod network (routed, no tunnel), all egress (NAT by the host), NodePorts | MetalLB VIPs, NodePorts, and the replies to what arrived on it; every other port is closed |

**Replies leave the way the request came in.** A connection that arrives on
`eth1` gets the conntrack mark `0x1000`; its replies carry it as a packet mark,
and the rule `fwmark 0x1000/0x1000 lookup 4200` sends them out of `eth1`.
Everything else leaves through `eth0`. A rule on the source address could not
do this: a reply from a Pod behind a VIP is forwarded traffic whose source
becomes the VIP only after routing.

**`eth1` serves Services only.** What arrives there passes when it is ICMPv6,
belongs to a known connection, or was translated by a Service (a VIP, a
NodePort); the API server, etcd, the kubelet and every other port answer on
`eth0` alone. IPv4 on `eth1` is dropped, and so is what a neighbour addresses to a Pod,
a Service or a node inside `fc00::/7`.

**Clusters are isolated.** Every cluster has an LXD bridge of its own with an
ACL that is not optional ([0019](decisions/0019-one-network-per-cluster.md)):
from `mgmt-1` into a workload cluster TCP 6443, the API server; from a workload
cluster nothing into another cluster, `mgmt-1` or an address of the host (LXD's
API, published API servers, sshd); the internet stays reachable. On `eth1`, one segment for all, they
see each other's VIPs and NodePorts only.

**Pods need no tunnel.** All nodes of a cluster are on its bridge, so each node routes to
every other node's Pods by that node's address (Calico's Felix, Cilium's
`autoDirectNodeRoutes`), with the full MTU. `pod_routing` of an add-on root and
`management_cluster_pod_routing` turn VXLAN on instead. The routes exist inside
the nodes only; the host has none.

**The external prefix is in no node.** The nodes take it from the router's
advertisements; only the clusters' VIP ranges name it. A new prefix is a new
range per cluster ([runbook](runbooks/change-external-prefix.md)).

The class chart puts on every node, through cloud-init before kubeadm:
`/etc/systemd/network/30-capi-ext.network` (RA routes to table 4200, the rules
that lead there: the mark, and what is sent through `eth1` by name), the packet
rules (`/etc/k8s-lab/ext-reply.rules` and `ext-guard-v4.rules`: chains of their
own in the node's mangle tables, loaded in one `--noflush` transaction per
family by `k8s-lab-ext-reply.service` at every boot), a kubelet drop-in that
requires that unit (a node that cannot load the rules never joins), and
for systemd-networkd `ManageForeignRoutes=no` and `ManageForeignRoutingPolicyRules=no`,
so that it leaves the CNI's routes alone. A node does not upgrade its own packages: new ones
come with new nodes. NodePorts answer on
every address of a node. The rules live in each node's own network namespace:
the host's firewall never sees them. The host loads the kernel modules they
need in a container (`nft_compat`, `xt_connmark`, `xt_mark`, `xt_conntrack`;
role `host`); a virtual machine loads its own.

**No cluster in containers needs `br_netfilter` in its own namespace.** Kernels from 7.3.11 on (6.18.71 of
the long-term series) do not offer it there: netfilter in a container does not see what a bridge in it
forwards. Calico has no bridge; the bootstrap cluster has one, and sends traffic to a Service
under the node's address, so that the answer passes the node and not only the bridge.

**Host ports into a cluster** (`ingress_proxy`, off by default) lead through
proxy devices of the cluster's load balancer to an address of its internal
MetalLB range on `eth0`, for clients that have no way to the external network.

**The host's firewall** is the host's. The roles write none; LXD keeps its NAT
and the ACLs of the internal bridges in its own table `inet lxd`. A host with its own nftables
ruleset must not `flush ruleset` (that deletes LXD's table), must accept
forwarded traffic of every internal bridge and `br-ext6` in every forward chain with a
`drop` policy (with `br_netfilter` loaded, bridged frames pass the host's
forward hook) by interface and not by address, since Pods' addresses pass
the internal bridges too, must not translate what stays inside one, needs IPv4
and IPv6 of its own for the nodes' egress, and lets
in the published API ports if they should be reachable, and LXD's own API port
(8443) only from where it is needed. On an external
segment shared with others, reserve the VIP ranges, and stop other LXD tenants
from sending router advertisements (`security.ipv6_filtering=true` on their
NICs, not on the nodes').

## Add-ons and checks

| Release | What it installs | Check |
|---|---|---|
| `cni-calico` | the tigera operator, which creates the Calico CRDs | — |
| `cni-calico-config` | the dual-stack `Installation` (direct routes between the nodes or VXLAN, nftables dataplane, outgoing NAT, the kubelet's addresses) and the `APIServer` | Calico's version runs on every node |
| `cni-cilium` | Cilium in place of Calico and kube-proxy, on virtual machines | its version runs on every node |
| `cni-gate` | nothing | **Gate B** — CNI viability |
| `metallb` | MetalLB in native L2 mode | — |
| `metallb-config` | the IPv6 address pool and an L2 advertisement on `eth1`; an internal IPv4 pool on `eth0` when asked for | **Gate A** — load-balancer viability |
| `rook-operator` | the Rook operator | — |
| `rook-cluster` | Ceph on the storage groups' host disks: `ceph-block`, `ceph-bucket`; the RBD driver | **Gate C** — storage viability |
| `cluster-doctor` | the health check's script and rights | the platform is healthy |

`mgmt-1` has Calico, MetalLB, `cni-gate` and `cluster-doctor`. Each check is a
`helm test`, and a failed check fails the playbook run or the Terraform apply:

- **Convergence check** (`capi-workload-cluster`): a Job of `kubectl wait`s —
  the topology is reconciled, the control plane and the MachineDeployments
  have finished rolling out and scaling, every machine is Ready, etcd and the
  control plane are healthy, the Cluster is Available — each condition counted
  only for the object's current generation. As a Job it survives a drain of the
  node it runs on.
- **Gate B**: two servers on two workers answer over IPv4 and IPv6, and not on
  the port a NetworkPolicy leaves out.
- **Gate A**: a LoadBalancer Service gets an address from the pool and
  answers it inside the cluster. Reachability from outside — from the host and
  from a client behind the external router — is what the scenarios check.
- **Gate C**: Ceph is `HEALTH_OK`, a volume written on one node is read on
  another, an object put into a bucket comes back.
- **cluster-doctor**: nodes, platform components, disruption budgets, APIs the
  next Kubernetes removes, volumes, Ceph.

In a workload cluster's add-on root the convergence check and the gates run
again whenever the Cluster's generation, its class revision or a release they
check changes.

## Upgrades

A new Kubernetes version or a changed node template passes the **upgrade gate**
([`tools/cluster_upgrade.py`](../tools/cluster_upgrade.py),
[why](decisions/0017-mandatory-upgrade-gate.md)): before the change the target is
allowed, the cluster has converged and is healthy, and etcd is saved to the
runner; after it every node runs the version and everything that was healthy is
healthy again. The cluster root's apply and the management playbook run it by
themselves and return when the rollout is over. Nothing switches it off.

| Survives an upgrade | Does not |
|---|---|
| every Kubernetes object, Secret and Helm release (etcd) | `emptyDir`, `hostPath` and anything else on a node's root disk |
| data on `ceph-block` volumes and in `ceph-bucket` buckets | Pod IPs, the nodes' own addresses and names |
| VIPs, the published API port, host ports into the cluster | the uptime of an application with one replica |

A cluster that is not healthy is repaired first
([repair-cluster.md](runbooks/repair-cluster.md)).

## Limitations

- One host, one failure domain; more control-plane machines protect against a
  node failing, not the host. Count every cluster's nodes against the
  host's memory: containers use what they need (about 1 GiB for a control-plane
  node at rest) up to their limit, virtual machines take all of theirs.
- `mgmt-1` has one control-plane machine by default: an upgrade surges to a
  second etcd member and back; a broken one is not replaced by itself. Back it up
  ([backup-restore.md](runbooks/backup-restore.md)).
- The disks of all clusters count against the node pool at their full size, with one more node per
  group for its rolling update, whether they are full or not.
- Kubernetes versions are those CAPN publishes an image for.
- Ceph on one host protects against a lost node or disk, not a lost host.
- A cluster's node type and CNI are chosen when it is created.
- Tested automatically: what the [scenarios](development.md#test-harness) show, a part of
  them in CI. Tested by drill: everything in the
  runbooks, each with its date and what was not exercised.

## Terms

| Term | Meaning |
|---|---|
| host | the machine LXD runs on |
| runner | the machine the playbook and Terraform run on (may be the host) |
| bootstrap cluster / bootstrap instance | the transient k3s API / its LXD container |
| management cluster, `mgmt-1` | the self-hosted cluster running Cluster API and CAPN |
| workload cluster | a cluster created on `mgmt-1` by Terraform |
| pivot | `clusterctl move` of the Cluster API objects from the bootstrap cluster to `mgmt-1` |
| CAPN | `cluster-api-provider-incus`, Cluster API's provider for Incus and LXD |
| handoff file | `handoff.json`, the management side's facts for the Terraform roots |
| Gate A, Gate B, Gate C | the load-balancer, CNI and storage acceptance tests |
| upgrade gate | the checks before and after a change of version or node template |
| worker group | workers of one size: one MachineDeployment |
| storage node | the machine of a worker group with a host disk |
| convergence check | the Cluster chart's test: the cluster has settled on its last change |
