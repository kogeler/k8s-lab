# 0019. Every cluster has an internal network of its own

Status: Accepted, 2026-12-25

## Context

Clusters on one LXD bridge share an L2 segment: every node reaches the kubelet, etcd and API
server of every other cluster, `mgmt-1` included, and a broken or compromised node can answer
for its neighbours' addresses. `mgmt-1`, in turn, needs exactly one thing of a workload
cluster: its API server (Cluster API connects to it, and to etcd through it). LXD
gives the project's restricted identity no right to create bridges, so a network is part of
the host, like a volume for Ceph.

## Decision

- One LXD bridge per cluster: `k8s_lab_internal_network_name` for `mgmt-1` and the bootstrap
  instance, one entry of `k8s_lab_cluster_networks` for each workload cluster. Role `lxd`
  creates the bridges; a cluster root names its own as the required `cluster.network`.
- Each bridge has an LXD network ACL. Nothing enters from another network, with one
  exception: `mgmt-1`'s subnets reach TCP 6443 of a workload cluster. The host itself is let
  in. Nothing leaves a workload cluster's network towards an address of the host, where LXD's
  API, the published API servers and sshd listen: the gateways, the bridges' link-local
  addresses, every address the host had when the role ran; DNS and DHCP are LXD's own exceptions. The internet
  stays reachable. The ACL works where the bridge meets the host, so traffic inside
  a cluster, Pod addresses included, never passes it.
- There is no input that turns this off, and the default is no network at all: profile `capi-base`
  has no `eth0`, only `capi-net-<network>` gives one. The class chart requires a
  network, puts its profile last and refuses extra devices that are NICs.
- One cluster per network, for the cluster's whole life. The upgrade gate
  ([0017](0017-mandatory-upgrade-gate.md)) refuses, before anything changes, a network another
  Cluster names in its annotation, and a live cluster's move to another one.

## Consequences

- A new workload cluster needs an entry in `k8s_lab_cluster_networks` and a playbook run first;
  spare networks can be declared ahead.
- `eth1` stays one segment for all clusters. Only VIPs and NodePorts answer there
  ([0011](0011-dual-nic-network-contract.md)), so clusters see each other's published Services
  and nothing else; router advertisements and neighbour discovery of that segment are shared. Separate external segments would take a VLAN per cluster.
- An address the host gets after the last playbook run (a new external prefix, a new lease) is
  not in the ACL until the next one. A host firewall that lets in from the internal bridges
  nothing but DNS and DHCP, and LXD's API from `mgmt-1`'s, does not depend on addresses
  ([deploy.md](../deploy.md#the-host)).
- A cluster's own `ingress_proxy` port on the host does not answer from inside the cluster.
- The host still tracks all clusters' connections in one table: Pod CIDRs of their own keep them apart.
- The role removes no network that has left the variable.
