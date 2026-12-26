# Change the node template

## When to use

A machine setting changes: the size of the control plane or of a worker group
(`control_plane`, `worker_groups`), kubelet arguments, kubeadm commands, LXD
profiles, devices or images (`cluster_class_values`) — the values of
`charts/capi-cluster-class`. Cluster API never edits a running machine: a
changed template is a new template object, and every machine made from the old
one is replaced.

The load balancer's values (`loadBalancer.*`) are different: CAPN creates the
load-balancer instance once and never replaces it, so a change reaches only a
cluster created afterwards.

## Preconditions

- The change is in the class chart's values. The chart reserves what the
  substrate needs — the kubelet's `feature-gates`, `node-ip` and `provider-id`,
  and the API server and controller-manager flags its `values.yaml` lists —
  and these are not inputs.
- The [upgrade gate](../architecture.md#upgrades) passes (the apply runs it), and a rolling replacement of the affected
  machines is acceptable now (a control-plane change replaces every
  control-plane machine, one at a time).
- One change per apply.

## Steps — workload cluster

1. Set the values in `cluster_class_values` of `<root>/cluster/terraform.tfvars`,
   e.g. a kubelet argument on the workers:

   ```hcl
   cluster_class_values = {
     worker = {
       kubeletExtraArgs = [{ name = "max-pods", value = "120" }]
     }
   }
   ```

2. Plan and apply the cluster root, then the add-on root. The plan updates the
   class release and the Cluster release (the class revision it records); the
   template whose spec changed gets a new name, the ClusterClass points at it,
   the old template is removed, and Cluster API replaces the machines made from
   it. The apply saves etcd first and returns when the machines are replaced and the
   gate has passed. Storage nodes go one at a time, however many groups change.

   ```bash
   terraform -chdir=<root>/cluster plan
   terraform -chdir=<root>/cluster apply
   terraform -chdir=<root>/addons apply
   ```

## Steps — `mgmt-1`

`mgmt-1`'s templates change with a new version of this repository's chart or with
its sizes (`management_cluster_controlplane_flavor`,
`management_cluster_worker_flavor`). Run `<playbook>`: the gate runs before and
after.

## Verify

```bash
kubectl --kubeconfig $MGMT -n $NS get kubeadmcontrolplanetemplates,kubeadmconfigtemplates,lxcmachinetemplates,lxcclustertemplates \
  -l app.kubernetes.io/instance=<cluster>-class
kubectl --kubeconfig $MGMT get machines -A
kubectl --kubeconfig <cluster kubeconfig> get nodes \
  -o custom-columns=NAME:.metadata.name,PODS:.status.capacity.pods
terraform -chdir=<root>/cluster plan -detailed-exitcode
terraform -chdir=<root>/addons plan -detailed-exitcode
```

The class release's templates carry the new name for the changed kind only;
the affected machines are new, the others unchanged; the setting shows on the
nodes; both plans exit 0.

## Rollback

Set the previous values and apply both roots again: the template gets its
previous name back (the name is a hash of its spec) and the machines are
replaced once more.

A rollout that is stuck on the new template is corrected the same way: the gate
lets the templates change while the rollout is under way
([repair-cluster.md](repair-cluster.md#stuck-rollout)). `helm rollback` of the class
release would pass by the gate: do not use it.

## Tested

2026-11-16, harness, `lab-default`: workers `max-pods=120` — worker template
`lab-default-md-0-boot-19b89306` → `…-83edcc44`, only the two workers replaced
(the convergence check waited 2 min), the nodes reported 120 pods; reverted —
the name `…-19b89306` back, the workers replaced again (2 min 18 s), 110 pods,
both plans clean.
