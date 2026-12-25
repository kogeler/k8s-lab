# 0013. Calico, or Cilium on virtual machines; MetalLB in native L2 mode

Status: Accepted, 2026-11-16, updated 2026-12-25

## Context

`mgmt-1` and the workload clusters are dual-stack and need network policy, on unprivileged
nodes on one host: every node is on one bridge, there is no router to peer with, no privilege for an eBPF dataplane, and
the internal network has no route back to the Pod CIDRs. VIPs must be announced on the external segment, on `eth1`. The
custom resources that configure each add-on need CRDs that appear only once its upstream
release runs: Calico's operator creates them at start, and MetalLB's chart ships them as
templates, so a pool in the same release does not validate at install. Calico's CRD chart as
a Helm release would exceed the 1 MiB limit of a release record.

## Decision

- Calico through the tigera operator, as two releases: `cni-calico` (the operator only; it
  creates its CRDs) and, after a read-only wait for those CRDs, `cni-calico-config` (the
  `Installation` and the `APIServer`). Gate B is a chart of its own for every CNI, `cni-gate`.
- Pods of different nodes reach each other without a tunnel, with either CNI: all nodes share
  the L2 network of `eth0`, so each node gets a route to every other node's Pods. Encapsulation
  would cost a header per packet and the work of wrapping it, for nothing. VXLAN stays an option
  (`pod_routing = "tunnel"`, `management_cluster_pod_routing`), for a host whose bridge does not
  pass Pod addresses and for comparison.
- The `Installation`: BGP off; pools without encapsulation, whose routes Felix sets
  (`clusterRoutingMode: Felix`: no BIRD, both families); the
  nftables dataplane, with kube-proxy in nftables mode; outgoing NAT on both families, so that
  Cluster API on `mgmt-1` reaches the workload API servers; node addresses are the kubelet's
  (`NodeInternalIP`), never the first address found. The pools list every field the
  operator defaults, so Helm's server-side apply does not conflict with it on upgrade.
- The operator tolerates the `NoSchedule` taints it needs before the CNI is up, but not the
  cordon: upstream's blanket `NoSchedule` toleration lets a drained operator Pod return to
  the node being drained, so the drain never ends.
- Cilium is the choice of a workload cluster of virtual machines (`cni`, fixed for the
  cluster's life): one release, `cni-cilium`, in place of kube-proxy, which kubeadm then does
  not install. It reaches the API server at the Cluster's control-plane endpoint; native
  routing with `autoDirectNodeRoutes`; egress masquerading on `eth0` only; Pod traffic through the node's
  routing and netfilter (`bpf.hostLegacyRouting`), where the connections of `eth1` are marked
  ([0011](0011-dual-nic-network-contract.md)). Its `kubeVersion` is the range Cilium tests,
  and the upgrade gate refuses a Kubernetes version outside of it.
- MetalLB in native L2 mode as two releases, whatever the CNI: `metallb` (upstream with FRR and frr-k8s off;
  upstream's default is frr-k8s) and, once a server-side dry run proves the webhook answers,
  `metallb-config`: an IPv6 pool, an `L2Advertisement` on `eth1` from workers only (the
  interface selector alone does not decide which node leads an address), and Gate A.
- `mgmt-1` always runs Calico. Another CNI or load balancer is a new wrapper chart and a module
  change.

## Consequences

- The host's netfilter sees Pod addresses inside the internal bridge, where it saw only the
  nodes'. LXD's NAT leaves traffic that stays in the bridge alone; a firewall or NAT of the
  host's owner must too. Gate B fails when a Pod does not see the address of its client.
- The routes are in the nodes' network namespaces only: the host has none to any Pod, and two
  clusters may have the same Pod CIDRs. Their connections share the host's conntrack table,
  though, so different CIDRs are better.
- The nodes must stay on one L2 network; a cluster over several would need the tunnel.
- Pod egress is NAT'ed on the node and again by
  LXD on the host.
- No BGP. In L2 mode one worker answers neighbor discovery for each VIP:
  the external segment must be one L2 domain that reaches every worker's `eth1`.
- Calico's CRDs belong to its operator, not to a Helm release. An upgrade moves a wrapper
  chart's dependency ([upgrade-addons.md](../runbooks/upgrade-addons.md)); its test waits until
  the operator reports the new Calico version.
