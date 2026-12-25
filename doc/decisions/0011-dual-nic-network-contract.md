# 0011. Two NICs per node: `eth0` carries the node, `eth1` serves Services only

Status: Accepted, 2026-11-16, updated 2026-12-25

## Context

A node needs a network for itself (kubelet, control plane, Pod traffic, egress) and a way in
for clients outside the host: NodePorts and MetalLB VIPs on a public IPv6 prefix. Kept apart,
node traffic cannot leak onto the external segment. Left to the defaults, the split is
incomplete: router advertisements on `eth1` give a node a second IPv6 default route, replies
to clients in other prefixes leave through `eth0`, every port of the node (API server, etcd,
kubelet) answers on the external segment too, and a CNI may pick the external address for
its tunnels: Calico did for IPv6. The external prefix belongs to a provider and can change,
which must not replace machines.

## Decision

- `eth0` is on the cluster's own LXD-managed bridge ([0019](0019-one-network-per-cluster.md);
  dual-stack, DHCP, NAT through the host): the
  main table's only default route, the kubelet's node IPs, Pod and node traffic, egress.
  Calico and Cilium take the nodes' InternalIPs.
- `eth1` is on the host's bridge of the external network: IPv6 only, addressed by the external
  router's advertisements, whose routes systemd-networkd puts into table 4200. No template and
  no kube-proxy setting names the prefix, and the main table knows nothing of the segment.
- Replies leave through the interface the request came in on. Connections that arrive on
  `eth1` get conntrack mark `0x1000` (a bit neither Cilium, Calico nor kube-proxy uses), their replies carry it, and `fwmark 0x1000/0x1000 lookup
  4200` sends them out through `eth1`. A rule on the source address cannot do this: a reply
  from a VIP is forwarded Pod traffic, whose source becomes the VIP only after routing.
  What is sent by a socket bound to `eth1` uses table 4200 too: MetalLB answers neighbour
  solicitations that way.
- `eth1` serves Services only. What arrives there passes when it is ICMPv6, belongs to a known
  connection or was translated by a Service (ctstate DNAT: a VIP, a NodePort); the rest is
  dropped, for the node and for forwarding. A list of ports to close would always miss the
  next one. IPv4 arriving on `eth1` is dropped.
- Cilium answers for Services in eBPF, where no mark is seen, and looks the way of an answer
  up by its source. In clusters without kube-proxy a second pair of rules serves that: from
  `2000::/3` to `fc00::/7` the main table, from `2000::/3` to anything else table 4200. The
  internal and the Pod networks therefore have to be ULA. (A rule with
  `suppress_prefixlength` would not do: `bpf_fib_lookup` ignores it.) Netfilter does not see
  Cilium's translation either, so its forwarding is not guarded there, and a Service with
  `hostNetwork` backends does not answer on `eth1`.
- Nothing on `eth1` is addressed to `fc00::/7`, where nodes, Pods and Services are: a neighbour on
  the segment could route such an address to a node. It is dropped on arrival, before a
  Service could translate it: by the same chains, or, in front of Cilium's programs, by a
  traffic-control filter of the node (Cilium attaches its own as the second filter,
  `bpf.enableTCX: false`: attached the newer way they would run first).
- NodePorts answer on every address of a node (`nodePortAddresses` `0.0.0.0/0` and `::/0`),
  so the host can reach them on the internal network too. MetalLB announces on `eth1`
  ([0013](0013-calico-and-metallb.md)).
- The rules are chains of the node's own in its mangle tables, loaded in one
  `ip6tables-nft-restore --noflush` transaction by a unit the kubelet requires: inside each
  node's network namespace, never in the host's firewall. networkd keeps routes and rules it did
  not create (`ManageForeignRoutes=no`, `ManageForeignRoutingPolicyRules=no`): otherwise it
  deletes the CNI's routes to the other nodes' Pods whenever it configures `eth0` again.
- Nodes do not upgrade their own packages (`APT::Periodic::Enable "0"`): the image has Ubuntu's
  unattended upgrades on, and a new systemd restarts systemd-networkd on a node at a time
  nobody chose. New packages come with a new node image, through a rollout.

## Consequences

- Role `host` loads `nft_compat`, `xt_connmark`, `xt_mark` and `xt_conntrack` for containers;
  node images must ship `ip6tables-nft`. A node that cannot load the rules never joins, and
  its journal says why.
- A host firewall must not `flush ruleset` and must accept forwarded traffic of every bridge
  ([architecture.md](../architecture.md)).
- A new prefix is a new VIP range per cluster and nothing else
  ([change-external-prefix.md](../runbooks/change-external-prefix.md)).
- A node reaches the external segment like any other destination: through `eth0`, the host and
  the external router. So does a Pod that calls another cluster's VIP.
- On a shared external segment the VIP ranges are reserved, and other tenants must not send
  router advertisements, which the nodes accept on `eth1`. A real provider router is the
  deployment's to check; the harness simulates one ([0016](0016-test-strategy.md)).
