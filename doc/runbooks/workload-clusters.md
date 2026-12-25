# Add or remove a workload cluster

Each workload cluster is a pair of Terraform roots — the cluster
(`terraform/modules/workload_cluster`), then its add-ons
(`terraform/modules/workload_addons`). Adding one is a new pair, on a network the
playbook has made for it; the same run makes a namespace of its own, if it wants one.

## When to use

Another workload cluster on the same `mgmt-1`, or one that is no longer
needed.

## Preconditions

- Room on the host for its nodes (on the 12 GiB harness: `mgmt-1` and two
  workload clusters of one control-plane machine and two workers each).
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

## Steps — add

1. Copy a pair of roots without their `.terraform/` and state (the fixture
   pair `lab-default` is the template):

   ```bash
   mkdir -p lab-two/cluster lab-two/addons
   cp lab-default/cluster/{main.tf,variables.tf,versions.tf,terraform.tfvars,.terraform.lock.hcl} lab-two/cluster/
   cp lab-default/addons/{main.tf,outputs.tf,variables.tf,versions.tf,terraform.tfvars,.terraform.lock.hcl} lab-two/addons/
   ```

   On the harness the copy goes next to `lab-default`: the fixture's module
   `source` and default `handoff_path` are relative to that directory. A
   deployment points them at a release of this repository and at its
   `handoff.json` (and at its `mgmt.kubeconfig` through `mgmt_kubeconfig_path`
   when Terraform runs on another machine than Ansible), and gives each root
   its own state backend ([deploy.md](../deploy.md#a-workload-cluster)).
2. Give it a network of its own: an entry in `k8s_lab_cluster_networks` that no
   cluster uses yet, then the playbook (it creates the bridge and updates the
   handoff; nothing else changes):

   ```yaml
   k8s_lab_cluster_networks:
     capi-default: {ipv4_address: "10.78.0.1/24", ipv6_address: "fd42:78:1::1/64"}
     capi-two: {ipv4_address: "10.80.0.1/24", ipv6_address: "fd42:80:1::1/64"}
   ```

   Spare entries save this step for later clusters.
3. Set its values. `lab-two/cluster/terraform.tfvars`:

   ```hcl
   cluster = {
     name               = "lab-two"
     kubernetes_version = "v1.37.0"
     network            = "capi-two"
     control_plane      = { count = 1 }
     worker_groups      = { default = { count = 2 } }
     pod_cidrs          = ["10.247.0.0/16", "fd42:80:2::/56"]
     service_cidrs      = ["10.96.0.0/16", "fd42:77:3::/112"]
   }
   ```

   Nodes are containers with Calico unless it says `node_type =
   "virtual-machine"` and, with those, `cni = "cilium"`: both are fixed for the
   cluster's life, as is `network`. Ceph needs storage groups and `ceph = { enabled = true }` in the
   add-on root ([ceph.md](ceph.md)).

   `lab-two/addons/terraform.tfvars`:

   ```hcl
   name = "lab-two"
   metallb = {
     pool = { rangeV6 = "2001:db8:42:100::400-2001:db8:42:100::4ff" }
   }
   ```

   Pods of different nodes reach each other through plain routes; `pod_routing =
   "tunnel"` here uses VXLAN instead. Give each cluster `pod_cidrs` of its own:
   the host tracks the connections of all clusters in one table.

   In another namespace, add it to both files: `namespace = "k8s-lab-two"`
   (unset, the roots take the handoff's `cluster_namespace`).
4. Apply the cluster root, then the add-on root:

   ```bash
   terraform -chdir=lab-two/cluster init
   terraform -chdir=lab-two/cluster apply
   terraform -chdir=lab-two/addons init
   terraform -chdir=lab-two/addons apply
   ```

5. Its kubeconfig ([kubeconfig.md](kubeconfig.md)):

   ```bash
   (umask 077; terraform -chdir=lab-two/addons output -raw kubeconfig > lab-two.kubeconfig)
   ```

## Host ports into a cluster

For clients that have no way to the external network, ports of the host can lead
to an ingress controller in the cluster, through its load-balancer instance:

1. In the add-on root, an internal range of the cluster's own, outside of
   LXD's DHCP range (of the cluster's network; by default `.2`–`.199`, else its `ipv4_dhcp_ranges`):

   ```hcl
   metallb = {
     pool = { rangeV6 = "…", internalRangeV4 = "10.78.0.200-10.78.0.209" }
   }
   ```

2. The ingress controller's Service (type LoadBalancer, IPv4) asks for one
   address of it: annotation `metallb.io/loadBalancerIPs: "10.78.0.200"`.
3. In the cluster root, the ports. With `proxy_protocol` the controller must
   expect the PROXY header and then sees the client's address:

   ```hcl
   ingress_proxy = {
     listen_address = "192.0.2.10"     # of the host
     target_address = "10.78.0.200"
     ports          = { http = 80, https = 443 }
     proxy_protocol = true
   }
   ```

Changing or removing `ingress_proxy` and applying the cluster root changes the
ports at once; no node is replaced. A host port that is in use fails the apply.

## Steps — remove

1. Destroy the add-on root, then the cluster root:

   ```bash
   terraform -chdir=lab-two/addons destroy
   terraform -chdir=lab-two/cluster destroy
   ```

   If the cluster's API no longer answers, skip the add-on root: its objects
   live inside the cluster and go with it ([teardown.md](teardown.md)).
2. Delete the pair of roots and their state; retire its namespace if it had
   one ([capn-identity.md](capn-identity.md)).

## Verify

```bash
kubectl --kubeconfig $MGMT get clusters -A
kubectl --kubeconfig lab-two.kubeconfig get nodes
lxc list --project $PROJECT                     # host
```

Added: the Cluster `Available`, its nodes `Ready`, every gate passed in the
add-on apply. Removed: no Cluster, no instance named after it, no Helm release
of it on `mgmt-1` (`helm list -A --kubeconfig $MGMT`).

## Rollback

Adding: destroy it as above. Removing cannot be undone; the cluster is
created anew from its roots.

## Tested

2026-11-16, harness, next to `mgmt-1` and `lab-default` (one control-plane
machine and two workers each). `lab-two` in namespace `k8s-lab-two`, created
with the CAPN identity rotated just before: cluster root 31 s, add-on root
about 1.5 minutes, both gates passed; 12 instances, 4.2 GB of 12 GB free.
Removed in the order above, the namespace retired.
