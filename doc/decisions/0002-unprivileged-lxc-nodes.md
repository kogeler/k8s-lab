# 0002. Nodes are unprivileged containers or virtual machines, with no privileged path

Status: Accepted, 2026-11-16, updated 2026-12-25

## Context

CAPN, the Cluster API infrastructure provider for Incus and LXD, creates nodes as virtual
machines or as containers, privileged or not. Root in a privileged container is root on the
host; LXD documents such containers as not root-safe. Kubernetes in a container needs
nesting for containerd, `/dev/kmsg`, kernel modules and a kubelet that accepts a user
namespace, and each of these is a reason to reach for privileges when something fails.

## Decision

- A container is always unprivileged: the bootstrap instance, `mgmt-1`'s nodes, every load
  balancer, and a workload cluster's nodes by default. No input, profile, toggle or
  documented fallback makes one privileged.
- A workload cluster may use LXD virtual machines (QEMU/KVM) instead, for all of its nodes,
  the control plane included (`node_type`, fixed for the cluster's life). They have a kernel
  of their own, so what needs one works there: Cilium's eBPF
  ([0013](0013-calico-and-metallb.md)) and Ceph's volumes ([0018](0018-ceph-on-host-disks.md)).
  Profiles `capi-vm-controlplane` and `capi-vm-worker` carry none of the container's
  concessions. LXD reports whether the
  host can run them, and `handoff.json` passes it on (`vm_supported`).
- The LXD project enforces it: `restricted=true` with
  `restricted.containers.privilege=unprivileged`, and host disks only from `/boot` and the directory of the released disks ([0018](0018-ceph-on-host-disks.md))
  ([`vars/main.yml`](../../ansible/roles/lxd/vars/main.yml)); the substrate scenario asserts
  that LXD refuses a privileged instance and a disk from `/etc`. CAPN's client certificate is
  restricted to that project ([`capn_identity`](../../ansible/roles/capn_identity/)).
- The container profiles carry what kubeadm needs, and no role input extends them:
  `security.nesting`, `security.idmap.isolated`, `mknod` and `setxattr` interception,
  `/dev/kmsg`, `/boot` read-only, a list of kernel modules, and an unconfined AppArmor profile
  through `raw.lxc`. The class chart sets `unprivileged: true`, replaces CAPN's kubeadm
  profile with these, and starts every kubelet in a container with
  `KubeletInUserNamespace=true`.
- A virtual machine gives the memory it frees back to the host: free page reporting of QEMU's
  balloon device, switched on through `raw.qemu.conf` in those profiles, since LXD has no key for it.
  Without it a machine keeps what it has touched once (measured on 4 GiB: 780 MiB against 3242 MiB
  after a load). It needs `restricted.virtual-machines.lowlevel: allow` in the project.
- When something does not work unprivileged, the answer is another component or virtual
  machines, never privileges.

## Consequences

- Root in a node maps to an unprivileged ID range of its own on the host, and CAPN's
  credentials cannot reach instances outside the project.
- It is not full confinement: nodes run with nesting, syscall interception and AppArmor
  unconfined, which the project has to allow (`restricted.containers.*`).
- A container cannot load kernel modules: role `host` loads them on the host, now and at boot.
- Whatever needs real privileges is out on containers: eBPF dataplanes, Pods that load modules
  or own devices. Node images must work unprivileged; CAPN's prebuilt
  `capi:kubeadm/<version>` images do, and exist for both node types.
- Whoever holds CAPN's client key can change the QEMU configuration of a virtual machine in the
  project, and with it what QEMU opens on the host. The key was already worth the clusters
  themselves; it is root-only on the host and in a Secret on `mgmt-1`, which no workload cluster reaches.
- Virtual machines take memory up to their limit, page cache included, and need nested virtualization on a host that is
  itself a virtual machine, the test VM included.
