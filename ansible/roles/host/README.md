# host

## Purpose

Prepares the host for LXD and the Kubernetes nodes inside it: the APT packages the
other roles need, kernel modules and sysctls, the opt root, and pinned `kubectl`,
`clusterctl` and `k3s`. It does not install LXD (role `lxd`) and never touches
the firewall.

## Requirements

- An x86_64 Debian 13+ or Ubuntu 22.04+ host, kernel 5.19 or newer, with swap off, reachable over SSH with
  `become`; facts gathered.
- Collections `ansible.posix` and `community.general`.
- No role dependencies.

## Inputs

Declared in `meta/argument_specs.yml`. The common variables `k8s_lab_opt_root`,
`k8s_lab_{kubectl,clusterctl,k3s}_version` and `k8s_lab_{kubectl,clusterctl,k3s}_sha256`
are required ([variable contract](../../../doc/variable-contract.md)); every
`host_*` input defaults to one of them. `host_enabled` and one
`host_flow_control_<area>` per area (`preflight`, `packages`, `kernel`, `dirs`,
`binaries`) switch the role or an area off.

`host_sysctls` is the map of sysctls the role sets. Its default is what the nodes need at least
([the values](../../../doc/deploy.md#sysctls)). The role sets exactly what the map says, so it lowers a limit
that is higher on the host. Where something else manages the host's sysctls, give `{}`: the role then sets none, and
its preflight only checks that none is too low.

```yaml
host_sysctls: {}
```

## What it changes

- APT: `snapd`, `ca-certificates`, `python3-cryptography`.
- Kernel: loads `overlay`, `br_netfilter`, `nf_conntrack`, and `nft_compat`,
  `xt_connmark`, `xt_mark`, `xt_conntrack` (the nodes' rules on `eth1`) and lists them in
  `/etc/modules-load.d/`; writes `host_sysctls` (IPv4 and IPv6 forwarding, inotify limits) to
  `/etc/sysctl.d/60-k8s-lab.conf` and applies it. With `{}` it removes that file; the values
  in force stay until `sysctl --system` or a reboot.
- Files: `<opt_root>/`, `<opt_root>/etc/`, `<opt_root>/bin/{kubectl,clusterctl,k3s}`
  (root, 0755).

## Re-running

Safe on a live host: packages are only added, nothing is restarted. A binary is
downloaded only when its digest differs from the pin, so a re-run with unchanged
pins needs no download host; a new version and digest in the common variables
replace the file in place. Forwarding on the host's interfaces makes the kernel
ignore router advertisements on them unless `accept_ra=2`: a host that takes its own
IPv6 default route from RA needs that setting on its uplink.

## Removing

Nothing removes this. To undo by hand: delete `<opt_root>`,
`/etc/sysctl.d/60-k8s-lab.conf` and the module entries in `/etc/modules-load.d/`.

## Tested by

`tests/molecule/substrate` (`verify/host.yml`), and every scenario built on it.
