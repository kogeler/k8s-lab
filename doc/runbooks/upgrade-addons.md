# Upgrade an add-on

## When to use

A new Calico, Cilium, MetalLB or Rook release is to be adopted, or one of this
repository's add-on charts changed. The upstream charts are dependencies of the wrapper charts
under `charts/`; a cluster gets a new version when its add-on releases are
upgraded — by the management playbook for `mgmt-1`, by each add-on root for a
workload cluster.

## Preconditions

- Release notes read. Calico upgrades from the two previous minor releases;
  the tigera-operator chart carries no CRDs, the operator applies them when its
  new Pod starts (`manageCRDs`). The MetalLB chart upgrades its own CRDs; this
  repository runs it in native L2 mode (`speaker.frr.enabled` and
  `frrk8s.enabled` false).
- The new version supports the clusters' Kubernetes versions: set the range it
  documents as `kubeVersion` of the wrapper chart. Helm refuses a cluster outside
  of it, and the upgrade gate a Kubernetes version outside of it.
- Cilium: one minor release at a time, the upstream upgrade notes read (its CRDs come
  with the agent). Rook: one minor release at a time; it changes Ceph only while
  the cluster is healthy, and `rook-operator` and `rook-cluster` move together.
- The cluster's API answers; an add-on root stops otherwise. The rest of the
  platform need not be healthy: a broken add-on may be repaired by its new version.

## Steps

1. In the wrapper chart (`charts/cni-calico`, `charts/cni-cilium`, `charts/metallb`, or
   `charts/rook-operator` and `charts/rook-cluster` together): the dependency's `version`, the matching
   `appVersion`, and the chart's own `version` (a patch or minor bump). For
   Calico also `appVersion` (and `version`) of `charts/cni-calico-config`:
   its test waits until the operator reports that version on every node, and
   `make check` refuses a mismatch. For Rook also the version of the `ceph-csi-drivers`
   dependency that its release names. `kubeVersion` is what the new release supports.
2. Update the dependency and check the result:

   ```bash
   helm dependency update charts/cni-calico
   make check
   ```

   This rewrites `Chart.lock`, which is committed; the archive under
   `charts/cni-calico/charts/` is not committed: `make deps` and every install
   fetch it.
3. `mgmt-1`: run `<playbook>`. The releases are upgraded in place; the run
   ends with every gate.
4. Each workload cluster: apply its add-on root. A changed release re-runs what
   depends on it: after `cni-calico` or `cni-calico-config`, the wait for the
   Calico CRDs, the version check and Gate B; after `cni-cilium`, the version check
   and Gate B; after `metallb` or `metallb-config`, the wait for the
   MetalLB webhook and Gate A; after a Rook release, Gate C. `cluster-doctor` checks
   the whole platform at the end. The convergence check runs only when the
   Cluster changes.

   ```bash
   terraform -chdir=<root>/addons plan
   terraform -chdir=<root>/addons apply
   ```

### Between direct routes and VXLAN

`pod_routing` (`direct`, the default, or `tunnel`) of an add-on root, or
`management_cluster_pod_routing` for `mgmt-1`; applied like a new version. Pods
of nodes that run different modes do not reach each other until the CNI has
rolled out everywhere, so expect a gap; Gate B then checks the result. With
Calico, Pods keep the MTU they started with (1500 for direct routes, less for
VXLAN): restart the workloads after the change. With Ceph the apply takes about
15 minutes longer: Ceph reports slow heartbeats until the gap has left its
averages, and the health check waits for `HEALTH_OK`.

## Verify

```bash
helm list -A --kubeconfig <cluster kubeconfig>
kubectl --kubeconfig <cluster kubeconfig> -n tigera-operator get deploy tigera-operator \
  -o jsonpath='{.spec.template.spec.containers[0].image}'
kubectl --kubeconfig <cluster kubeconfig> -n calico-system rollout status daemonset calico-node
kubectl --kubeconfig <cluster kubeconfig> -n metallb-system get pods
kubectl --kubeconfig <cluster kubeconfig> -n kube-system rollout status daemonset cilium         # Cilium
kubectl --kubeconfig <cluster kubeconfig> -n rook-ceph get cephcluster,deployments -L rook-version # Rook
```

The releases show the new chart versions, the images the new release, the
DaemonSets rolled out, `kubectl --kubeconfig <cluster kubeconfig> get
installation default -o jsonpath='{.status.calicoVersion}'` the new Calico
version; the gate of the upgraded add-on passed in the apply (every gate in the
playbook run).

## Rollback

Set the previous versions in the wrapper chart, update the dependency again
and repeat steps 3–4. Read the release notes first: an upgrade that changed CRDs may not
go back cleanly.

## Tested

2026-11-16, harness: Calico v3.33.0 → v3.33.1 (released that day) with the
steps above — the dependency and appVersion of `cni-calico`, the appVersion of
`cni-calico-config`, `helm dependency update`, `make check`, one playbook run
for both clusters (the converge applies the add-on root too): the operator
became v1.44.1 on both, the releases upgraded in place, and the `Installation`
reported v3.33.1 once the last calico-node was updated, about two minutes after
the operator — the moment Gate B waits for (its wait was run afterwards on both
clusters and passed; by hand it times out for v3.33.0). Not exercised: an
upgrade with that wait already in place (no newer Calico), and a MetalLB
upgrade (0.16.2 is the newest release; its steps are the same).

2026-12-25, harness, `lab-vm` under the client of `make test-upgrade-ceph`: Cilium 1.20.6 → 1.20.5
→ 1.20.6 and Rook 1.21.5 → 1.21.4 → 1.21.5 (operator, cluster and CSI driver) through the add-on
root, about 5 minutes each way, Gate C waiting until every Ceph daemon ran the new version. No
confirmed record lost, no additional interruption of the VIPs.

2026-12-25, harness: `lab-vm` (Cilium, Ceph) from VXLAN to direct routes and back under the same
client, about a minute each for the rollout: writes to the store stopped for up to 42 s, the
VIPs for up to 15 s, no confirmed record lost. `mgmt-1` (Calico, containers) both ways within
half a minute. Between Pods of two nodes one TCP stream went from 3.5 to 10.3 Gbit/s with
Cilium on virtual machines, from 16.5 to 26.4 Gbit/s with Calico on containers (IPv4, nested
virtualization: only the ratio means something).
