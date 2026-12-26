# Teardown

## When to use

- **A workload cluster**: it is no longer needed.
- **Everything**: the host leaves the lab — every cluster, `mgmt-1`, and what
  the roles put on the host. [`examples/example-a`](../../examples/example-a/README.md) has a
  playbook for a host of its kind (its `playbooks/destroy.yml`); the steps below are the procedure.

## Preconditions

- Backups taken of anything worth keeping ([backup-restore.md](backup-restore.md)).
- For a workload cluster: `$MGMT` works. Its API should answer; if it does not,
  skip the add-on root (its objects live inside the cluster and go with it).
- For everything: a root shell on the host. If the host serves other LXD
  tenants, keep LXD and the shared host settings (step 4).

## Steps — a workload cluster

```bash
terraform -chdir=<root>/addons destroy
terraform -chdir=<root>/cluster destroy
```

Ceph's data goes with the cluster, volumes still in use included; its disks are
not wiped ([ceph.md](ceph.md#before-a-new-cluster-on-the-same-disks)). Once
the add-on root of a cluster with Ceph is destroyed, only its cluster root is left to
destroy: Ceph's objects stay half-deleted, and the add-ons cannot be applied again. The etcd
snapshots in `backup_dir` stay.

Then delete the pair of roots and their state; retire its namespace if it had
one of its own ([capn-identity.md](capn-identity.md)).

Helm does not track hook objects: a hook or a check that failed earlier leaves
its Job, Pod, ServiceAccount, Role and ConfigMap on `mgmt-1` after the release
is gone (the publication hook's Pod mounts the CAPN identity). Remove what is
left of the cluster's two releases:

```bash
kubectl --kubeconfig $MGMT -n $NS delete job,pod,serviceaccount,role,rolebinding,configmap \
  -l 'app.kubernetes.io/instance in (<cluster>,<cluster>-class)'
```

## Steps — everything

1. Every workload cluster as above.
2. `mgmt-1` and the project (host). `mgmt-1` manages itself and cannot delete
   its own machines, so its instances go through LXD directly:

   The names below are the reference values (`$PROJECT`, the network, the
   pool, the bridge, `<k8s_lab_opt_root>`): substitute your deployment's.

   ```bash
   P=capi-lab
   for i in $(lxc list --project $P --format csv -c n); do lxc delete --project $P --force $i; done
   for f in $(lxc image list --project $P --format csv -c f); do lxc image delete --project $P $f; done
   for p in $(lxc profile list --project $P --format csv -c n | grep -vx default); do lxc profile delete --project $P $p; done
   lxc project delete $P
   ```

3. The LXD objects outside the project (host):

   ```bash
   lxc network delete capi-int
   lxc network acl delete capi-int
   # and both for every network of k8s_lab_cluster_networks
   lxc storage delete capi-fast
   for f in $(lxc config trust list --format csv -c nf | sed -n 's/^k8slab-capn-[0-9a-f]*,//p'); do lxc config trust remove $f; done
   lxc config unset core.https_address      # not on a host whose owner uses the listener
   lxc query -X DELETE /1.0/image-registries/capn
   ```

4. The host (host): the external bridge (unless it was yours before), the
   binaries and the identity, the thin pool.

   ```bash
   rm /etc/systemd/network/30-br-ext6.netdev /etc/systemd/network/30-br-ext6.network \
      /etc/systemd/network/31-br-ext6-uplink.network
   networkctl reload && ip link delete br-ext6
   systemctl disable --now k8s-lab-disks.service; rm -rf /dev/k8s-lab   # with lxd_disk_sources
   rm -f /etc/systemd/system/k8s-lab-disks.service /usr/local/sbin/k8s-lab-disks
   rm -rf /opt/capi-lab
   k8s-lab-pool remove                      # after LXD's pool; the volume group and all else in it stay
   systemctl disable --now k8s-lab-pool.service
   rm -rf /etc/systemd/system/k8s-lab-pool.service /usr/local/sbin/k8s-lab-pool \
      /etc/lvm/profile/k8s-lab-pool.profile /etc/k8s-lab
   ```

   On a host that is only the lab's, also `snap remove --purge lxd`, the
   `snapd` snap, the APT packages role `host` installed (`snapd`,
   `python3-cryptography`, `lvm2`, `thin-provisioning-tools`),
   `/etc/sysctl.d/60-k8s-lab.conf` and the module files role `host` wrote
   under `/etc/modules-load.d/` (`overlay`, `br_netfilter`, `nf_conntrack`,
   `nft_compat`, `xt_connmark`, `xt_mark`, `xt_conntrack`); on a shared host they may serve
   others (forwarding, the bridge netfilter modules).
5. The runner: `<k8s_lab_artifacts_dir>` (kubeconfigs, the handoff file) and
   the roots' Terraform state.

## Verify

```bash
lxc project list; lxc network list; lxc storage list; lxc config trust list    # host
ip -br link show br-ext6; ls /opt/capi-lab                                     # host: both gone
```

Only the default project; no `capi-int`, no `capi-fast`, no `k8slab-capn-*`
trust entry; `core.https_address` empty; no `br-ext6`, no `/opt/capi-lab`.

## Rollback

None: the deployment is rebuilt from its repository (`<playbook>`, then the
roots) and its backups.

## Tested

2026-11-16, harness, steps 1–5 except the optional removals of step 4:
`lab-default` destroyed in 47 s (add-on root 17 s); `mgmt-1`'s four instances,
three images, four profiles, the project, network, pool, trust entry,
listener, registry, bridge and `/opt/capi-lab` removed;
the listing above then showed only LXD's defaults. A workload cluster was also
removed this way in the second-cluster drill
([workload-clusters.md](workload-clusters.md)) and by every scenario with one.
