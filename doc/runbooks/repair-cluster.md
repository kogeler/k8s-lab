# Repair a cluster

## When to use

The upgrade gate refused ([upgrade-kubernetes.md](upgrade-kubernetes.md)), a
check of an add-on root failed, or a cluster misbehaves. The order is always:
diagnose, repair, let the gate pass, then upgrade.

## Preconditions

`$MGMT` works, or the host does. When `mgmt-1` itself is down:
[backup-restore.md](backup-restore.md).

## Diagnose

```bash
# what blocks an upgrade, with the section below that fixes it
helm test cluster-doctor -n cluster-doctor --kubeconfig <cluster kubeconfig> \
  --filter name=cluster-doctor-check --logs
# whether Cluster API has converged on the last change
helm test <cluster> -n $NS --kubeconfig $MGMT --timeout 2m
kubectl --kubeconfig $MGMT -n $NS get cluster,kcp,md,machines
```

What repairs itself: a worker or control-plane machine whose node is not Ready
is replaced after 15 minutes, when it is the only one of its group; a workload
whose Pods can start again. What another apply repairs: a deleted add-on release
(add-on root), an interrupted upgrade (cluster root), a stuck rollout after its
values are corrected (cluster root). The rest is below.

## node-not-ready

Alone in its group: wait 15 minutes. Several at once, or a storage node: find out
why. A container or virtual machine that does not run is started on the host:

```bash
lxc list --project $PROJECT                                         # host
lxc start --project $PROJECT <node>                                 # host
lxc exec --project $PROJECT <node> -- journalctl -u kubelet -n 100  # host
```

A node without a Machine (`kubectl --kubeconfig $MGMT -n $NS get machines` does not
list it) is a leftover: `kubectl --kubeconfig <cluster kubeconfig> delete node <node>`.

A worker that does not come back is replaced by deleting its Machine
(`kubectl --kubeconfig $MGMT -n $NS delete machine <name>`). A storage node: only
when Ceph has all its other nodes ([ceph.md](ceph.md)).
*Repaired when* `kubectl get nodes` shows every node `Ready`.

## node-cordoned

Somebody drained it, or an interrupted rollout did. If its Machine is not being
deleted: `kubectl --kubeconfig <cluster kubeconfig> uncordon <node>`.
*Repaired when* no node shows `SchedulingDisabled`.

## platform-component

A Deployment, DaemonSet or StatefulSet of a platform namespace has Pods that are
not ready. `kubectl -n <namespace> describe` and `logs` name the cause; no memory
left on the nodes: add a machine to a group or a group of a larger size
([scale.md](scale.md)). A release somebody changed by hand: apply the add-on root
(`mgmt-1`: run `<playbook>`). *Repaired when* the finding is gone.

## control-plane

The API does not answer, or a control-plane Pod is not ready.

- `mgmt-1` and the host's load: [troubleshooting](../troubleshooting.md).
- The published port is gone (`lxc config device show --project $PROJECT
  <cluster>-…-lb` has no `api-proxy`): the hook that adds it runs with every
  upgrade of the Cluster release. Run it again without changing anything:

  ```bash
  helm upgrade <cluster> <checkout>/charts/capi-workload-cluster -n $NS --kubeconfig $MGMT --reuse-values
  ```

- One of three control-plane nodes is broken: it is replaced after 15 minutes,
  or at once by deleting its Machine. Kubeadm Control Plane removes its etcd
  member.
- Two of three are broken: etcd has no quorum. Start their instances. If they
  are lost, restore the snapshot on the last one
  ([backup-restore.md](backup-restore.md#recovery--a-workload-cluster-without-quorum)).

*Repaired when* `kubectl get --raw /readyz` answers `ok`.

## disruption-budget

A PodDisruptionBudget allows no eviction, so a node with its Pods never drains.
Either its Pods are not ready (repair the application) or it asks for as many as
there are: more replicas, or a smaller `minAvailable`. A budget of Rook: Ceph is
recovering ([ceph.md](ceph.md)); wait. *Repaired when*
`kubectl get pdb -A` shows at least 1 under ALLOWED DISRUPTIONS.

## removed-api

Something calls an API the next minor version removes. Find the caller and
update it:

```bash
kubectl --kubeconfig <cluster kubeconfig> get --raw /metrics | grep '^apiserver_requested_deprecated_apis'
```

Each API server counts since its start, so a caller that is gone is still
counted: restart them one after the other, waiting until each is Ready again
(`lxc exec --project $PROJECT <control-plane node> -- sh -c 'crictl stop $(crictl ps -q --name kube-apiserver)'`).
*Repaired when* no line has `removed_release` of the next version.

## volume

A PersistentVolumeClaim is `Lost`, or bound to another volume than before the
upgrade: its PersistentVolume was deleted. Restore it from the etcd snapshot's
moment or from the application's backup, or delete the claim if its data is not
needed. *Repaired when* no claim is `Lost`.

## workload

An application that was ready before the upgrade is not. The rollout is over; the
application needs its owner. The gate waits for it so that nobody overlooks it:
repair it. If you removed it on purpose, take it, and only it, out of the record
and apply again; everything else is still compared:

```bash
K="kubectl --kubeconfig <cluster kubeconfig> -n cluster-doctor"
$K get configmap cluster-doctor-baseline -o jsonpath='{.data.state}' \
  | jq -c '.ready -= ["Deployment <namespace>/<name>"] | del(.volumes["<namespace>/<claim>"])' >state.json
$K create configmap cluster-doctor-baseline --from-file=state=state.json --dry-run=client -o yaml \
  | $K replace -f -
```

## ceph

`ceph status` and `ceph health detail` in the toolbox name the cause:
[ceph.md](ceph.md). A warning you have read and accept is silenced in Ceph itself
(`ceph health mute <code>`), which the gate respects.

## stuck-rollout

```bash
kubectl --kubeconfig $MGMT -n $NS get machines -o wide
kubectl --kubeconfig $MGMT -n $NS describe machine <the one that does not progress>
kubectl --kubeconfig $MGMT -n capn-system logs deploy/capn-controller-manager --tail=100
```

- A new machine cannot start because its template is wrong (an image that does
  not exist, a device LXD refuses): correct the values in the cluster root and
  apply again. The gate lets a template change through while a rollout is
  under way, as long as the version stays, etcd has quorum and Ceph is `HEALTH_OK`
  or `HEALTH_WARN`.
- Cluster API does nothing at all: `kubectl --kubeconfig $MGMT -n $NS get cluster <cluster>
  -o jsonpath='{.spec.paused}'` prints `true` when a `clusterctl move` (a backup, the copy
  before an upgrade of `mgmt-1`) was cut off. `kubectl … patch cluster <cluster> --type
  merge -p '{"spec": {"paused": false}}'`.
- An old machine does not go: its node does not drain. `describe machine` names
  the Pods; usually a [budget](#disruption-budget).

*Repaired when* the convergence check passes.

## pending-release

`helm list` shows a release as `pending-upgrade` or `pending-install`: Helm was
killed in the middle, and every later operation refuses. Roll back to the last
deployed revision, then apply again:

```bash
helm history <release> -n <namespace> --kubeconfig <kubeconfig>
helm rollback <release> <last deployed revision> -n <namespace> --kubeconfig <kubeconfig>
```

A `pending-install` has no such revision: `helm uninstall` it. Never uninstall
`<cluster>` or `<cluster>-class`: that deletes the cluster. A `pending-upgrade` of
these two is rolled back to the revision that is live, the one before the pending; no
other: an older one would replace machines without the gate.

## Verify

The diagnosis above finds nothing; the next apply passes the gate.

## Rollback

Not applicable.

## Tested

2026-12-25, harness, by `make test-upgrade`: a worker image that does not exist (the apply gave
up after its timeout, the next one with the right values ended the rollout and passed the
gate); a worker stopped by force (replaced by itself after 15 minutes, its VIP answered again
after 16 s); a cordoned node and a blocking budget, found and named. By hand: a node without a
Machine deleted, a failed gate repeated by the next apply. Not exercised: the lost quorum, a
removed API, a lost volume, `pending-*` releases.
