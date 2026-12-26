# Host or LXD configuration change

## When to use

An input of role `host` (the versions and checksums of the binaries under
`k8s_lab_opt_root/bin`) or of role `lxd` (settings of the bridge, the internal
network, the storage pool, the project, the profiles, the listener) changes on
a host that runs clusters. For the LXD snap itself see [lxd.md](lxd.md).

## Preconditions

- The change is an input in `defaults/main.yml` of the role (or a common
  `k8s_lab_*` variable). Role `lxd` updates objects in place through the LXD
  API; it never re-creates a network, pool or profile that instances use, and
  it never restarts the daemon.
- Names are fixed for the life of a deployment: the project, the network, the
  pool, the bridge, `k8s_lab_management_cluster_name`,
  `k8s_lab_cluster_namespace`, `k8s_lab_infrastructure_secret_name` and
  `k8s_lab_opt_root`. A new name creates a second object next to the one in
  use: a new project moves CAPN's identity away from every running node, and a
  new management cluster name makes the next run bootstrap a second `mgmt-1`.
- Two changes are refused before anything happens: another layout of a live node pool
  ([below](#the-node-pool)), and new
  `lxd_network_ipv4_address`/`lxd_network_ipv6_address` while instances are
  attached (it would strand them). Both mean new nodes; plan them as a
  rebuild.

## Steps

1. Set the input in `group_vars/all.yml`, e.g. the internal network's lease
   time:

   ```yaml
   lxd_network_dhcp_expiry: "336h"
   ```

2. Run `<playbook>`. Every role checks the live state and changes only what
   differs; the clusters keep running.

## The node pool

`lxd_pool` describes the LVM thin pool with the root disks of all nodes. Its state (host):

```bash
k8s-lab-pool status            # size and maximum, data and metadata in use, the mirror, every cluster
journalctl -u k8s-lab-pool     # when it grew, and warnings
```

It grows by itself, on its own devices, to `max_size_gib`; it cannot be full, since no cluster gets
disks beyond that. On a live pool:

| Change | |
|---|---|
| a larger `size_gib`, `max_size_gib`, `metadata_size_gib`; `autoextend`; `zero`, `discards`, `when_full` | set it, run `<playbook>` |
| `slow_disk_tuning` | the bitmap of the mirror at once; etcd and controllers of `mgmt-1` in the same run and of each other cluster at its next `terraform apply`: the control-plane nodes are replaced one by one |
| a smaller size; another `type`, `devices`, `stripes`, `stripe_size_kib`, `chunk_size_kib` | refused: another pool, and new clusters |
| a smaller `max_size_gib` | accepted down to what the pool has grown to and the instances' disks take |

`slow_disk_tuning: true` is for disks that cannot keep up with etcd of all clusters. Signs: `etcdserver: request
timed out` from any client, `slow fdatasync` or `leader changed` in etcd's log (`kubectl -n kube-system logs etcd-<node>`), controllers that restart with "leader
election lost". It makes the control planes patient, not fast: a node that really died is noticed after 10 seconds.

A larger `max_size_gib` needs that room on the devices. The run also writes it into the handoff, from
where the next `terraform plan` of a cluster knows it.

### A disk of the node pool

The pool is a mirror and `k8s-lab-pool status` says `degraded`. The nodes go on with the other disk.
While LVM misses the old one it changes nothing in the volume group: **the pool does not grow** (the
service says so in its journal) **and LXD creates no node**, so neither an upgrade nor the replacement of a broken
machine works. Repair it soon. The group is yours, so the repair is LVM's own commands (host, as root):

```bash
VG=vg-lab POOL=lxd-nodes NEW=/dev/disk/by-id/<new disk>-part2
lvs -a -o lv_name,lv_attr,devices $VG       # volumes on the lost disk ("unknown", attribute p)
pvcreate $NEW
vgextend $VG $NEW
lvconvert --repair $VG/${POOL}_tdata $NEW
lvconvert --repair $VG/${POOL}_tmeta $NEW
vgreduce --removemissing $VG
```

`vgreduce` refuses while another volume of the group was on the lost disk: that volume is gone, `lvremove`
it (one of Ceph's after its OSD was taken out, [ceph.md](ceph.md#replace-a-disk)) and repeat `vgreduce`.

Then put the new path in the place of the old one in `lxd_pool.devices` and run `<playbook>`: it
accepts another device only for one that has left the group. `k8s-lab-pool status` counts
`rebuilding` up to `in sync`; until then the pool has one copy.

A disk that comes back with its data (a cable, a slot) is not a new one: `vgextend --restoremissing
$VG <disk>`, then `lvchange --refresh $VG/$POOL`.

When another disk of the same group fails, one of Ceph's, the same holds for the whole group until
`vgreduce --removemissing`.

## Verify

```bash
lxc network get capi-int ipv4.dhcp.expiry                                  # host: the new value
ssh <host> sudo lxc list --project $PROJECT --format json \
  | jq -r '.[] | [.name, .status, (.state.pid|tostring)] | @tsv'          # same PIDs as before
```

The playbook reports the change once (a second run changes nothing), the
setting holds the new value, every instance runs with the init PID and
addresses it had, the published API servers answer.

## Rollback

Set the previous value and run `<playbook>` again.

## Tested

2026-11-16, harness, both clusters running: `lxd_network_dhcp_expiry`
168h → 336h — one change (`update capi-int`), the network showed 336h, all ten
instances kept their PIDs and addresses, both API servers answered; reverted to
168h the same way. Every playbook run of the session also ran both roles over
live clusters without a change. Not exercised: limiting a run with `--tags`.

2026-12-25, scenarios `pool` and `storage`: the changes and refusals of the table; one disk of the mirror
pulled under three clusters and an empty one put in its place with the commands above, no
instance restarted. Not exercised: `--restoremissing`.
