# Add or remove a workload cluster

<!-- run in examples/example-a -->

Each workload cluster is a pair of Terraform roots: the cluster
(`terraform/modules/workload_cluster`), then its add-ons
(`terraform/modules/workload_addons`). Adding one is a new pair, on a network the
playbook has made for it, with room for its disks in the node pool.

The commands are those of a repository like [`examples/example-a`](../../examples/example-a/README.md), run at
its top: roots in `terraform/clusters/<name>/`, the kubeconfigs and `handoff.json` in `credentials/`.
`lab-a` is the cluster it has, `lab-two` the new one.

## When to use

Another workload cluster on the same `mgmt-1`, or one that is no longer
needed.

## Preconditions

- Memory on the host for its nodes, and room for their disks ([below](#disks)).
- A name of its own: it names the Helm releases, the ClusterClass, the LXD
  instances, and the published API port (`20000 + adler32(name) mod 10000`;
  if two names land on the same port, give one an explicit port through the
  module input `api_proxy = { port = … }`).
- A VIP range on the external network that no other cluster uses.
- Pod CIDRs of its own (the host tracks the connections of all clusters in one
  table), the IPv6 ones in `fc00::/7`, none overlapping an internal network or the
  external prefix. Service CIDRs may repeat. Neither changes on a live cluster.
- Its namespace holds the CAPN identity Secret: `k8s_lab_cluster_namespace`,
  or one added through [capn-identity.md](capn-identity.md).

## Disks

`disk_gib` is a node's root disk: the system and the images of the platform take 6 to 8 GiB, the rest
is for images of applications, logs and `emptyDir`. 15 GiB hold a node of a test cluster, 20 a control-plane
node, 40 a worker with some tens of images. A disk takes only what is written to it, but counts in full.

Against the node pool a cluster counts as

```text
(control plane + 1) × disk_gib  +  for each worker group (count + 1) × disk_gib  +  5
```

(the one more is the node a rolling update adds; none for a group with a `host_disk`). The sum of
all clusters, `mgmt-1` included, and 20 GiB for images must not exceed `lxd_pool.max_size_gib`. What is
taken, in GiB per cluster, and what there is for all:

```bash
kubectl --kubeconfig credentials/mgmt.kubeconfig get clusters -A \
  -o custom-columns='CLUSTER:.metadata.name,DISKS:.metadata.annotations.k8s-lab\.io/disk-gib'
jq .node_disks_gib credentials/handoff.json
```

`terraform plan` refuses what does not fit, a new cluster, more nodes or a larger `disk_gib`, before
anything changes. To make room, use smaller disks, or raise `lxd_pool.max_size_gib` when its devices have the
space ([host-and-lxd.md](host-and-lxd.md#the-node-pool)) and run `make host`.

## Steps — add

1. A network of its own: an entry in `k8s_lab_cluster_networks`
   (`ansible/inventory/group_vars/all.yml`) that no cluster uses yet:

   ```yaml
   k8s_lab_cluster_networks:
     lab-a: {ipv4_address: "10.91.0.1/24", ipv6_address: "fd42:91:1::1/64"}
     lab-two: {ipv4_address: "10.92.0.1/24", ipv6_address: "fd42:92:1::1/64"}
   ```

   ```bash
   make host      # makes the bridge and updates credentials/handoff.json; nothing else changes
   ```

   Spare entries save this step for later clusters.
2. A copy of the roots, without their `.terraform/`, lock file and state:

   ```bash
   mkdir -p terraform/clusters/lab-two/{cluster,addons}
   cp terraform/clusters/lab-a/cluster/{main.tf,encryption.tofu,terraform.tfvars} terraform/clusters/lab-two/cluster/
   cp terraform/clusters/lab-a/addons/{main.tf,encryption.tofu,terraform.tfvars} terraform/clusters/lab-two/addons/
   ```

   With a state backend, give each root a key of its own.
3. Its values. For the cluster root, `terraform.tfvars` in `lab-two/cluster`:

   ```hcl
   cluster = {
     name               = "lab-two"
     kubernetes_version = "v1.37.0"
     network            = "lab-two"
     control_plane      = { count = 3, disk_gib = 15 }
     worker_groups      = { default = { count = 2, disk_gib = 15 } }
     pod_cidrs          = ["10.247.0.0/16", "fd42:92:2::/56"]
     service_cidrs      = ["10.96.0.0/16", "fd42:92:3::/112"]
   }
   ```

   Nodes are containers with Calico unless it says `node_type =
   "virtual-machine"` and, with those, `cni = "cilium"`: both are fixed for the
   cluster's life, as is `network`. Ceph needs groups with a `host_disk`
   ([ceph.md](ceph.md)).

   For the add-on root, in `lab-two/addons`:

   ```hcl
   name    = "lab-two"
   metallb = { pool = { rangeV6 = "2001:db8:42:100::c00-2001:db8:42:100::cff" } }
   ceph    = { enabled = false }
   ```

   Pods of different nodes reach each other through plain routes; `pod_routing =
   "tunnel"` of the module uses VXLAN instead.

   In another namespace: `cluster_namespace` in `management` of the cluster root's module, and
   `namespace` of module `access` in the add-on root (`lab-a` takes both from the handoff).
4. The cluster root, then the add-on root and the kubeconfig:

   ```bash
   make cluster addons CLUSTER=lab-two
   kubectl --kubeconfig credentials/lab-two.kubeconfig get nodes
   ```

## Host ports into a cluster

For clients that have no way to the external network, ports of the host can lead
to an ingress controller in the cluster, through its load-balancer instance:

1. In the add-on root, an internal range of the cluster's own, outside of
   LXD's DHCP range (of the cluster's network; by default `.2`–`.199`, else its `ipv4_dhcp_ranges`):

   ```hcl
   metallb = {
     pool = { rangeV6 = "…", internalRangeV4 = "10.92.0.200-10.92.0.209" }
   }
   ```

2. The ingress controller's Service (type LoadBalancer, IPv4) asks for one
   address of it: annotation `metallb.io/loadBalancerIPs: "10.92.0.200"`.
3. In the cluster root, the ports: any that are free on the host, the same on the Service. Without
   `listen_address` they listen on every IPv4 address of the host, and its firewall says who reaches
   them. With `proxy_protocol` the controller must
   expect the PROXY header and then sees the client's address:

   ```hcl
   ingress_proxy = {
     listen_address = "192.0.2.10"     # of the host; 0.0.0.0 by default
     target_address = "10.92.0.200"
     ports          = { http = 80, https = 443 }
     proxy_protocol = true
   }
   ```

Changing or removing `ingress_proxy` and applying the cluster root changes the
ports at once; no node is replaced. A host port that is in use fails the apply.

[`examples/example-a`](../../examples/example-a/README.md#internal-and-public-services) has all of it, with Traefik, a CA of the
cluster's own and names that need no DNS: for services that should open from the LAN and not from the internet.

## Steps — remove

1. The add-on root, then the cluster root, in one command; `mgmt-1` and the other clusters stay:

   ```bash
   make destroy-cluster CLUSTER=lab-two CONFIRM=lab-two
   ```

   If the cluster's API no longer answers, skip the add-on root, whose objects
   live inside the cluster and go with it: `terraform -chdir=terraform/clusters/lab-two/cluster destroy`
   ([teardown.md](teardown.md)). With Ceph its volumes are left as they are: before another cluster takes them,
   or this one is made again, [empty them](ceph.md#before-a-new-cluster-on-the-same-disks).
2. Delete the pair of roots and their state; retire its namespace if it had
   one ([capn-identity.md](capn-identity.md)). Its network stays. To remove it
   too, delete its entry in `k8s_lab_cluster_networks`, then on the host
   `lxc network delete lab-two && lxc network acl delete lab-two`.

## Verify

```bash
kubectl --kubeconfig credentials/mgmt.kubeconfig get clusters -A
kubectl --kubeconfig credentials/lab-two.kubeconfig get nodes
lxc list --project $PROJECT                     # host
k8s-lab-pool status                             # host: its nodes and what they use
```

Added: the Cluster `Available`, its nodes `Ready`, every gate passed in the
add-on apply. Removed: no Cluster, no instance named after it, no Helm release
of it on `mgmt-1` (`helm list -A --kubeconfig credentials/mgmt.kubeconfig`).

## Rollback

Adding: destroy it as above. Removing cannot be undone; the cluster is
created anew from its roots.

## Tested

2026-12-26, `examples/example-a` on its test host, the node pool on two emulated hard disks, next to `mgmt-1`
and `lab-a` with Ceph. The commands above as they are: `lab-two` was refused in the plan while `max_size_gib`
was 400, and created, with one control-plane node instead of three, after 435 (cluster and add-on roots with
all gates: 21 minutes on these disks). `make destroy` was refused while it existed, `make destroy-cluster`
without a name and without `CONFIRM` too. Removed in 2 minutes; no Cluster, Machine or Helm release of it was
left, and every machine of the other two clusters was the same as before.
