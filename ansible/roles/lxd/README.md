# lxd

## Purpose

LXD from its snap and everything the Cluster API nodes run on: the external host
bridge, CAPN's image registry, the restricted project, the LVM thin pool of all root disks, the internal
network, the LXD API listener for CAPN and the node profiles. It creates no
instance and never restarts one.

## Requirements

- Role `host` (a dependency: snapd, kernel modules, forwarding).
- An LVM volume group with room for the node pool on the devices `lxd_pool` names (the role creates,
  extends and removes no group and no physical volume), and an uplink
  interface for the external network that is not the interface of the default route.
- On a host whose owner runs LXD: LXD 6.10.4 or later with `snap set lxd lvm.external=true`, and the external bridge
  (`lxd_flow_control_snap: false`, `lxd_flow_control_bridge: false`).
- Collection `community.general`.

## Inputs

Declared in `meta/argument_specs.yml`. Required: `lxd_pool`,
`lxd_uplink_interface` while the role creates the bridge, and the common variables
`k8s_lab_project_name`, `k8s_lab_storage_pool_name`,
`k8s_lab_internal_network_name`, `k8s_lab_internal_ipv4_address`, `k8s_lab_cluster_networks`
([variable contract](../../../doc/variable-contract.md)).
`lxd_enabled` and one `lxd_flow_control_<area>` per area (`snap`, `bridge`,
`preflight`, `disks`, `registry`, `project`, `storage`, `network`, `listener`, `profiles`) switch the role
or an area off.

## What it changes

- Snaps `snapd` and `lxd` (on `lxd_snap_channel`), with automatic refreshes of
  `lxd` held and the host's LVM instead of the one in the snap.
- `/etc/systemd/network/30-<bridge>.netdev`, `30-<bridge>.network`,
  `31-<bridge>-uplink.network`: an address-free bridge with the uplink as its port.
- The thin pool `<vg>/<name>` of `lxd_pool`, with the LVM tag `k8s-lab.pool`
  ([0020](../../../doc/decisions/0020-node-disks-in-one-thin-pool.md)); `/usr/local/sbin/k8s-lab-pool` (`k8s-lab-pool status`:
  size, consumption per cluster, limits, state of the mirror), its settings `/etc/k8s-lab/pool.json`, the LVM profile
  `k8s-lab-pool`, and `k8s-lab-pool.service`, which extends the pool while it fills. No other volume of the group is touched.
- With `lxd_disk_sources`: device nodes of the named devices in `/dev/k8s-lab`, made at every
  boot by `k8s-lab-disks.service`; the project may use these disks of the host and no others.
- LXD: image registry `capn`; project `<lxd_project_name>` (restricted:
  unprivileged containers only, disks from the pool, `/boot` or `/dev/k8s-lab`, the registries
  `builtin,capn`); pool `<lxd_storage_pool_name>` on the thin pool;
  the management cluster's network `<lxd_network_name>` and one per entry of
  `lxd_cluster_networks` (NAT, DHCPv4, router advertisements), each with a network ACL of the
  same name that closes it to all others and a profile `capi-net-<network>`
  ([0019](../../../doc/decisions/0019-one-network-per-cluster.md)); `core.https_address` on every address of the host, with
  `lxd_listener_port` or the port it had; profiles `capi-base`, `capi-bootstrap`,
  `capi-controlplane`, `capi-worker`, `capi-vm-controlplane`, `capi-vm-worker`.

## Re-running

Safe on a live host; with unchanged inputs nothing is written. An object is
created when missing and updated only in the keys the role sets:

- Profiles are replaced as a whole when they differ (keys added by hand are
  removed). LXD applies device changes and live-updatable settings to the running
  instances that use the profile at once; settings that take effect at start do so
  at the next start. The role restarts nothing: node changes otherwise reach a
  cluster when Cluster API replaces its nodes.
- A changed address of an internal network is refused while instances are on it; a network
  that left `lxd_cluster_networks` stays;
  another type, device, stripe or chunk size is refused for a live pool, as is a smaller one. A larger
  `size_gib` or `max_size_gib` and another `autoextend` are applied at once; a pool that has grown is no change.
- A changed `lxd_snap_channel` refreshes LXD in place (instances keep running; the
  database is upgraded one way). Point releases within the channel arrive only by
  `snap refresh lxd` by hand.
- Bridge files that change are applied by a `systemd-networkd` reload; the MTU is in the
  `.network` file as well, since a reload does not update an existing netdev.

## Removing

Nothing removes this. LXD objects can be deleted with `lxc` once no instance uses
them; `snap remove lxd` removes LXD with every instance.

## Tested by

`tests/molecule/substrate` (`verify/lxd.yml`), `pool`, `storage`, and every scenario built on it.
