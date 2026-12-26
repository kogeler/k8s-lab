# Upgrade Kubernetes

## When to use

A workload cluster or `mgmt-1` moves to a newer Kubernetes patch or minor
release. Only the version changes: the machine templates name their image as
`kubeadm/VERSION` and CAPN substitutes the version, so no template rotation is
involved. Cluster API replaces the control-plane machines first, one at a time,
then the worker groups one after the other.

## What the gate does

The cluster root's apply and the playbook run the
[upgrade gate](../architecture.md#upgrades) themselves; no input skips it.

Before anything changes, it refuses when: the version goes back or skips a
minor; CAPN has no image for it; an installed add-on does not support it;
Cluster API has not converged; the platform is not healthy (`cluster-doctor`);
an add-on's gate fails. Then it saves etcd to `backup_dir` on the runner.
Afterwards it waits for the rollout and checks that every node runs the version,
that every workload that was ready is ready and every volume bound, and the
add-ons' gates.

What does not survive, by design: `emptyDir`, `hostPath` and anything else on a
node's root disk, Pod IPs, the nodes' own addresses. An application with one
replica is interrupted while its node is drained.

## Preconditions

- The release notes of the Kubernetes version are read.
- The installed Cluster API release supports the target version (its support
  matrix; for `mgmt-1`, the range for management clusters). Upgrade the
  providers first when it does not ([upgrade-providers.md](upgrade-providers.md)),
  and an add-on that does not support it ([upgrade-addons.md](upgrade-addons.md)).
- Nothing else changes in the same apply or run (a combined change can roll the
  machines twice).
- Room on the host for one more machine per rolling group, and in `backup_dir`
  for the snapshot (tens of MiB). The snapshots hold every Secret of the cluster
  and are never deleted: keep the directory private and prune it yourself.

The versions CAPN publishes:

```bash
curl -sS https://images.linuxcontainers.org/capn/streams/v1/images.json \
  | jq -r '.products | keys[]' | grep '^kubeadm:' | sort -V
```

## Steps — workload cluster

1. Set the version in `<root>/cluster/terraform.tfvars`:

   ```hcl
   cluster = {
     kubernetes_version = "v1.37.0"
     # …
   }
   ```

2. Apply the cluster root. It returns when the rollout is over and checked. It
   may be interrupted: the rollout goes on, and the next apply waits for it.

   ```bash
   terraform -chdir=<root>/cluster apply
   ```

3. Apply the add-on root, whose checks follow the Cluster:

   ```bash
   terraform -chdir=<root>/addons apply
   ```

## Steps — `mgmt-1`

1. Set `k8s_lab_kubernetes_version` in `group_vars/all.yml`.
2. Run `<playbook>`. Role `management_cluster` runs the gate, copies the
   Cluster API objects of every cluster to `<k8s_lab_opt_root>/backup/` on the
   host, upgrades the Cluster release and waits.

   While the control plane changes hands (the new etcd member joins, the old
   one leaves) the `mgmt-1` API can stop answering for a moment; the gate retries.

## When the gate refuses

The message names the finding and the section of
[repair-cluster.md](repair-cluster.md) that fixes it. Nothing has changed: repair,
then apply again. When the gate *after* fails, the rollout is under way or over:
repair, apply again, and the gate checks again.

## Verify

```bash
kubectl --kubeconfig $MGMT get machines -A \
  -o custom-columns=CLUSTER:.spec.clusterName,NAME:.metadata.name,VERSION:.spec.version,PHASE:.status.phase --no-headers
kubectl --kubeconfig <cluster kubeconfig> get nodes
terraform -chdir=<root>/cluster plan -detailed-exitcode
terraform -chdir=<root>/addons plan -detailed-exitcode
```

Every Machine of the cluster at the new version and `Running`, every node
`Ready` at the new version, both plans exit 0.

## Rollback

None: Cluster API does not downgrade a control plane. A failed rollout is
repaired and finished. The snapshot is the last resort
([backup-restore.md](backup-restore.md)): it brings back the objects of the
moment before the upgrade, for a control plane of the old version.

## Tested

2026-12-25, harness, `make test-upgrade` (containers, Calico): `lab-default` (3 control-plane
machines, 2 workers) v1.36.4 → v1.37.0 in one apply of about 8 minutes, both halves of the
gate included, then `mgmt-1` (1 + 2) through the playbook. A client asked once a second from
outside: the longest gap of a VIP was 3 s, of the published API server 4 s. No Namespace,
workload, Service, ConfigMap, Secret or CRD was lost or re-created. The gate refused, each
before any release changed: two minor versions ahead, a downgrade, a version without an image,
a cordoned node together with a budget that allows no eviction.

`lab-vm` (virtual machines, Cilium, Ceph on three storage nodes; 3 + 4) v1.35.5 → v1.36.4
under a client that wrote a record a second to a volume and a bucket: about 25 minutes, every
storage node replaced, one missing at a time, no confirmed record lost. The store has one
replica: it was away for 3.5 minutes while its volume moved. The gate refused v1.37.0, which
this Cilium does not support. New templates for every worker group at once: the same.

Not exercised: a Kubernetes upgrade interrupted by the loss of the host.
