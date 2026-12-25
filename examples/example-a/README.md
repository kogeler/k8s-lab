# Example A: one server, virtual machines, Ceph

A deployment repository for one bare-metal server, complete: Ansible for the host and
`mgmt-1`, Terraform for a workload cluster. It runs as it is on the test host of k8s-lab
(`make example-up` at the root of that repository); for a server of your own, copy the
directory into a repository of its own and change what the last two sections name.

| | Nodes | Each (limits) |
|---|---|---|
| `mgmt-1` | 3 control plane, 2 workers: LXC containers, Calico | 2 CPUs, 4 GiB |
| `lab-a`, control plane | 3 virtual machines, Calico | 2 CPUs, 4 GiB, disk 20 GiB |
| `lab-a`, workers | 4 virtual machines, each with a Ceph OSD on an SSD of its own; monitors on 3 | 4 CPUs, 8 GiB, disk 40 GiB |

The limits add up to 64 GiB. Containers take what they use, and the virtual machines give
memory they free back to the host. Pods talk over direct routes, from outside the clusters are
reached by the IPv6 addresses of MetalLB alone; no port of the host is forwarded.

```text
Makefile                     every command below
.tool-versions               programs on the runner
ansible/                     the host and mgmt-1
  inventory/hosts.yml        how to reach the host
  inventory/group_vars/all.yml   everything about the host, the networks and mgmt-1
  playbooks/management.yml   makes and upgrades; playbooks/destroy.yml removes
terraform/clusters/lab-a/    the workload cluster: cluster/ first, then addons/
credentials/                 kubeconfigs, the handoff to Terraform, etcd snapshots (not in Git)
```

## The host, before the first run

Yours to prepare; the roles check it and change none of it but a listener of LXD on a single
address, which becomes one on every address. The full list is in `doc/deploy.md` of k8s-lab.

- LXD 6.10.4 or later from the snap (`6/candidate` while `6/stable` is older), `/dev/kvm`.
- The bridge `br-ext`: the external network with its IPv6 router advertisements behind one of
  its ports, no address of the host on it, `MulticastSnooping=no`.
- Logical volumes without a file system: `/dev/vg-system/lxd` for the nodes' root disks
  (300 GiB; the disks grow as they fill), and one of 100 GiB or more on each of four SSDs,
  `/dev/vg-ssd-{a,b,c,d}/ceph`.
- `IPv6AcceptRA=yes` on the interface of the default route when its IPv6 route comes from
  router advertisements: the role turns forwarding on, and the kernel then ignores them.
- A firewall: LXD's port and the API servers (20000–29999, 16443 during the first run) for the
  runner only; the bridges `lab-mgmt`, `lab-a` and `br-ext` may forward.

On the runner: the programs of `.tool-versions`, Ansible and the Python package `kubernetes`
(k8s-lab's own environment has both: `uv run --project <k8s-lab> make …`), `git`, `openssl`.

## Run

```bash
make deps      # collections and charts
make check     # syntax and types
make host      # LXD objects, mgmt-1: 15–20 minutes
make cluster   # lab-a's machines
make addons    # Calico, MetalLB, Ceph and their checks
kubectl --kubeconfig credentials/lab-a.kubeconfig get nodes
```

Any of them again changes nothing. A change is made in the files and applied with the same
commands; an upgrade is another version, one minor at a time: `k8s_lab_kubernetes_version` and
`make host` for `mgmt-1` first, then `kubernetes_version` in `cluster/terraform.tfvars` and `make cluster
addons`. The upgrade gate checks the cluster before and after and cannot be skipped. Runbooks:
`doc/runbooks/` of k8s-lab.

`make destroy CONFIRM=k8s-lab` removes both clusters, every object in LXD and the data on the
volumes. What you prepared stays.

## Your server

Every address in the example is from a range for documentation. Replace:

1. `ansible/inventory/hosts.yml`: the host's address and user.
2. `ansible/inventory/group_vars/all.yml`: `k8s_lab_lxd_host_address`, `lxd_bridge_name`,
   `lxd_storage_source`, `lxd_disk_sources`, `management_cluster_metallb_vip_range_v6`; the internal
   subnets if the host uses them already.
3. `terraform/clusters/lab-a/addons/terraform.tfvars`: the range of MetalLB, next to `mgmt-1`'s in
   the same external prefix.
4. Names, if you want others. A cluster's name is its directory, `name` in both
   `terraform.tfvars` and `CLUSTER` in the `Makefile`. Names and networks are fixed once a cluster lives.

Another cluster is another directory next to `lab-a`, another network in `k8s_lab_cluster_networks`
and `make cluster addons CLUSTER=<name>`.

## A repository of its own

Copy the directory, then change where k8s-lab comes from: a comment at each place shows the line.

| File | From | To |
|---|---|---|
| `Makefile` | `K8S_LAB_VERSION ?=` | `K8S_LAB_VERSION ?= v3.0.0`: `make deps` clones the release into `vendor/k8s-lab` |
| `ansible/ansible.cfg` | `roles_path = ../../../ansible/roles` | `roles_path = ../vendor/k8s-lab/ansible/roles` |
| `terraform/clusters/lab-a/*/main.tf`, three `source` | `../../../../../../terraform/modules/…` | `git::https://github.com/kogeler/k8s-lab.git//terraform/modules/…?ref=v3.0.0` |

Then `make deps check`. The release is the same in all of them; a new one is a change of
all of them, and `.tool-versions`, `ansible/collections/requirements.yml` and the pins at the end of
`group_vars/all.yml` follow that release. Decide where the Terraform state lives (the comment on
`backend` in each root): it is a file next to the root now, Git ignores it, and it holds the
cluster's admin kubeconfig.
