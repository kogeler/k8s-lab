# Change the external IPv6 prefix

## When to use

The external network the nodes' `eth1` is on moves to another IPv6 prefix (a new
allocation from the provider, a renumbering). The nodes take the prefix from
the router's advertisements; only each cluster's MetalLB VIP range names it. No
machine is replaced and nothing restarts.

## Preconditions

- The router of the external network advertises the new prefix. It should
  withdraw the old one (advertise it with a lifetime of zero) rather than just
  stop: until then the nodes keep addresses in both.
- New VIP ranges inside the new prefix, one per cluster, none overlapping.

## Steps

1. In `group_vars/all.yml`, `mgmt-1`'s range:

   ```yaml
   management_cluster_metallb_vip_range_v6: "2001:db8:44:100::200-2001:db8:44:100::2ff"
   ```

2. In each workload cluster's `<root>/addons/terraform.tfvars`, its range:

   ```hcl
   metallb = {
     pool = { rangeV6 = "2001:db8:44:100::300-2001:db8:44:100::3ff" }
   }
   ```

3. Run `<playbook>`, then apply each add-on root. MetalLB gives every
   LoadBalancer Service an address of the new range; Gate A checks the result.

   ```bash
   terraform -chdir=<root>/addons apply
   ```

4. A Service that asks for one address (`metallb.io/loadBalancerIPs`) keeps
   asking for the old one and gets none: change its annotation.

   ```bash
   kubectl --kubeconfig <cluster kubeconfig> get svc -A \
     -o custom-columns=NS:.metadata.namespace,NAME:.metadata.name,ASKS:.metadata.annotations.metallb\.io/loadBalancerIPs,HAS:.status.loadBalancer.ingress[*].ip
   ```

5. DNS records and whatever else names a VIP or a node's external address.

## Verify

- Every node's `eth1` has an address in the new prefix
  (`lxc query /1.0/instances/<node>/state?project=$PROJECT` on the host); one in
  the old prefix may stay for up to two hours, deprecated.
- A LoadBalancer Service has a VIP in the new range and answers from outside the
  external link; a NodePort answers on a node's new address.

## Rollback

The same procedure with the old prefix.

## Tested

2026-12-24, harness, by scenario `day2` (`tests/molecule/day2/tasks/prefix.yml`):
the harness router withdraws `2001:db8:42:100::/64` and advertises
`2001:db8:44:100::/64`, both clusters get new ranges; the VIPs answer from the
host and from a client behind the router, NodePorts on the new node addresses,
no Machine was replaced and no kube-proxy restarted. Not exercised: a Service
with an address of its own (step 4).
