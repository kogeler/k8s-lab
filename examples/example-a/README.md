# Example A: one server, virtual machines, Ceph

A deployment repository for one bare-metal server, complete: Ansible for the host and
`mgmt-1`, OpenTofu for a workload cluster, with its state encrypted. It runs as it is on the test host of k8s-lab
(`make example-up` at the root of that repository); for a server of your own, copy the
directory into a repository of its own and change what the last two sections name.

| | Nodes | Each (limits) |
|---|---|---|
| `mgmt-1` | 1 control plane, 2 workers: LXC containers, Calico | 2 CPUs, 4 GiB, disk 15 GiB |
| `lab-a`, control plane | 3 virtual machines, Calico | 2 CPUs, 4 GiB, disk 20 GiB |
| `lab-a`, workers | 4 virtual machines, each with a Ceph OSD on an SSD of its own; monitors on 3 | 4 CPUs, 8 GiB, disk 40 GiB |

The limits add up to 56 GiB. While the one control plane of `mgmt-1` is away `lab-a` works on and only changes
of clusters wait; `lab-a` has three of its own. Containers take what they use, and the virtual machines give
memory they free back to the host. Of a worker's 8 GiB Ceph reserves 3 to 4, about 4 are left for
applications, 16 GiB in all; for some hundreds of Pods give each worker 12 to 16 GiB (`memory_gib`), or more
workers: a node runs 110 Pods at most, those of the platform included. Pods talk over direct routes, from outside the clusters are
reached by the IPv6 addresses of MetalLB alone; no port of the host is forwarded.

```text
Makefile                     every command below
.tool-versions               programs on the runner
ansible/                     the host and mgmt-1
  inventory/hosts.yml        how to reach the host
  inventory/group_vars/all.yml   everything about the host, the networks and mgmt-1
  playbooks/management.yml   makes and upgrades; playbooks/destroy.yml removes
terraform/clusters/lab-a/    the workload cluster: cluster/ first, then addons/
credentials/                 kubeconfigs, the handoff to OpenTofu, etcd snapshots (not in Git)
```

## The host, before the first run

Yours to prepare; the roles check it and change none of it but a listener of LXD on a single
address, which becomes one on every address. The full list is in `doc/deploy.md` of k8s-lab.

- LXD 6.10.4 or later from the snap (`6/candidate` while `6/stable` is older), using the host's LVM
  (`snap set lxd lvm.external=true && systemctl reload snap.lxd.daemon`); `/dev/kvm`.
- The bridge `br-ext`: the external network with its IPv6 router advertisements behind one of
  its ports, no address of the host on it, `MulticastSnooping=no`.
- One LVM volume group, `vg-lab`, on six disks: two hard disks for the pool of the nodes' disks, and four SSDs with one volume
  each for Ceph ([below](#disks)). The pool the playbook makes itself.
- `IPv6AcceptRA=yes` on the interface of the default route when its IPv6 route comes from
  router advertisements: the role turns forwarding on, and the kernel then ignores them.
- A firewall: LXD's port and the API servers (20000–29999, 16443 during the first run) for the
  runner only; the bridges `lab-mgmt`, `lab-a` and `br-ext` may forward.

### Disks

One volume group on six disks:

| Disk | In `vg-lab` |
|---|---|
| HDD 1, 2 | the node pool `lxd-nodes`, a mirror (`raid1`) of up to 400 GiB: made and extended by the playbook, on these two only |
| SSD 1, 2, 3, 4 | one logical volume each, `ceph-a` to `ceph-d`, handed to one worker of `lab-a` as a raw disk: made by you |

```bash
vgcreate vg-lab /dev/disk/by-id/ata-HDD-{1,2} /dev/disk/by-id/nvme-SSD-{1,2,3,4}
lvcreate --extents 100%PVS --name ceph-a vg-lab /dev/disk/by-id/nvme-SSD-1     # b, c, d likewise, on 2, 3, 4
```

What the disks are is said in two places, since a virtual machine cannot see it: `media` of `lxd_pool`
(here `hdd`) and `host_disk_media` of each worker group (here `ssd`). Both are `ssd` by default. The pool
carries etcd of every cluster, which waits for each write: with a choice, give it SSDs. `slow_disk_tuning: true`
makes the control planes patient: on a model of two hard disks the installation failed without it
(`etcdserver: request timed out`). Where the disks keep up set it to `false`; it changes on live clusters
too: `make host`, then `make cluster addons`.

Ceph's volumes are linear and pinned to an SSD, never mirrored: Ceph keeps three copies on three SSDs by itself.
All four are of one size, 100 GiB or more. HDDs 1 and 2 have 401 GiB or more, and nothing else takes that space.

**`max_size_gib` is a ceiling, not consumption.** The pool takes 100 GiB on each of its two disks and grows
while the nodes fill their disks. But the 400 must stay free on both: the pool gets what the
nodes are promised, or a full disk would stop etcd of every cluster at once. A cluster counts with

```text
(control plane + 1) × its disk  +  for each worker group (count + 1) × its disk  +  5 for the load balancer
```

where the one more is the node a rolling update adds; a group with a `host_disk` adds none, since its old
node goes first.

| | GiB |
|---|---|
| `lab-a` | 4 × 40 + (3 + 1) × 20 + 5 = 245 |
| `mgmt-1` | (1 + 1) × 15 + (2 + 1) × 15 + 5 = 80 |
| images | 20 |
| **together** | **345 of 400** |

`tofu plan` refuses a cluster, more nodes or larger disks that do not fit. A small test cluster of
three control-plane nodes and two workers with disks of 15 takes 4 × 15 + 3 × 15 + 5 = 110: for it raise
`max_size_gib` to 460 first, if the two disks have the room, and run `make host`.

A worker of 40 GiB holds the system (4), the images of Kubernetes, Calico and Rook (4), about 40 images of
applications (16) and logs, `emptyDir` volumes and a Ceph monitor (4), and stays below the 60 % at which
a storage node starts to delete unused images. `k8s-lab-pool status` on the host shows what the clusters use.

What happens when a disk fails is in `doc/runbooks/host-and-lxd.md` (the mirror) and `doc/runbooks/ceph.md` of
k8s-lab. As the disks share a group, no node is created and the pool does not grow until the
failed one has left it, whichever of the six it is.

On the runner: the programs of `.tool-versions`, Ansible and the Python package `kubernetes`
(k8s-lab's own environment has both: `uv run --project <k8s-lab> make …`), `git`, `openssl`.

## Run

```bash
make deps      # collections and charts
make check     # syntax and types
make host      # LXD objects, mgmt-1: 15–20 minutes
export TF_VAR_state_passphrase=…   # encrypts the state: see "The state"
make cluster   # lab-a's machines
make addons    # Calico, MetalLB, Ceph and their checks
kubectl --kubeconfig credentials/lab-a.kubeconfig get nodes
```

Any of them again changes nothing. A change is made in the files and applied with the same
commands; an upgrade is another version, one minor at a time: `k8s_lab_kubernetes_version` and
`make host` for `mgmt-1` first, then `kubernetes_version` in `cluster/terraform.tfvars` and `make cluster
addons`. The upgrade gate checks the cluster before and after and cannot be skipped. Runbooks:
`doc/runbooks/` of k8s-lab.

`make destroy-cluster CLUSTER=lab-a CONFIRM=lab-a` removes one workload cluster with its data and
touches nothing else. `make destroy CLUSTER=lab-a CONFIRM=k8s-lab` removes it, then `mgmt-1`, every
object in LXD, the node pool and the data on Ceph's volumes; it refuses, before it deletes anything, while
there is another workload cluster. Neither has a default. The volume group and your volumes stay.

## The state

OpenTofu writes down what it has made in a state file next to each root; that of `addons` holds the
cluster's admin kubeconfig. Both, and saved plans, are encrypted (`encryption.tofu`) with a passphrase of 16
characters or more from the environment, `TF_VAR_state_passphrase`. `cluster`, `addons`, `destroy-cluster` and
`destroy` need it and stop without it. **Without the passphrase the state is lost**: keep a copy away from
the runner (`openssl rand -base64 32` makes one).

A secret manager can hand it over for one command, for example [SOPS](https://getsops.io/) from an encrypted
file, which may be in Git:

```bash
sops exec-env secrets.env 'make cluster addons'
```

`credentials/` is not encrypted: keep it on an encrypted disk. Another passphrase, and other ways to keep it:
`doc/runbooks/state-encryption.md` of k8s-lab.

## Your server

Every address in the example is from a range for documentation. Replace:

1. `ansible/inventory/hosts.yml`: the host's address and user.
2. `ansible/inventory/group_vars/all.yml`: `k8s_lab_lxd_host_address`, `lxd_bridge_name`,
   `lxd_pool`, `lxd_disk_sources`, `management_cluster_metallb_vip_range_v6`; the internal
   subnets if the host uses them already.
3. `terraform/clusters/lab-a/addons/terraform.tfvars`: the range of MetalLB, next to `mgmt-1`'s in
   the same external prefix.
4. Names, if you want others. A cluster's name is its directory, `name` in both
   `terraform.tfvars` and `CLUSTER` in the `Makefile`. Names and networks are fixed once a cluster lives.

Another cluster is another directory next to `lab-a`, another network in `k8s_lab_cluster_networks`,
room for its disks in the node pool ([Disks](#disks)), and `make cluster addons CLUSTER=<name>`.

## A repository of its own

Copy the directory, then change where k8s-lab comes from: a comment at each place shows the line.

| File | From | To |
|---|---|---|
| `Makefile` | `K8S_LAB_VERSION ?=` | `K8S_LAB_VERSION ?= v3.2.0`: `make deps` clones the release into `vendor/k8s-lab` |
| `ansible/ansible.cfg` | `roles_path = ../../../ansible/roles` | `roles_path = ../vendor/k8s-lab/ansible/roles` |
| `terraform/clusters/lab-a/*/main.tf`, three `source` | `../../../../../../terraform/modules/…` | `git::https://github.com/kogeler/k8s-lab.git//terraform/modules/…?ref=v3.2.0` |

Then `make deps check`. The release is the same in all of them; a new one is a change of
all of them, and `.tool-versions`, `ansible/collections/requirements.yml` and the pins at the end of
`group_vars/all.yml` follow that release. Decide where the state lives (the comment on `backend` in
each root): it is a file next to the root now, and Git ignores it.
