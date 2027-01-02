# Quickstart: the local lab

The whole flow on a local Debian 13 VM: host, LXD, bootstrap cluster, `mgmt-1`,
pivot, and a workload cluster through Terraform. The VM plays the host; your
machine is the runner. About 15 minutes on a warm cache.

## Prerequisites

On the runner (Linux, x86_64):

- KVM (`/dev/kvm` readable and writable by you) and libvirt's system daemon
  (`qemu:///system`, you in the `libvirt` group).
- Vagrant with the `vagrant-libvirt` plugin.
- 16 GiB of free memory and 100 GiB of disk: the VM gets 12 GiB and 8 vCPUs,
  plus two sparse disks for the mirrored node pool (`K8SLAB_MEM_MB`, `K8SLAB_VCPUS`,
  `K8SLAB_LXD_POOL_GB` change that).
- [uv](https://docs.astral.sh/uv/), Python of the version in `.python-version`, and the other programs of
  [`.tool-versions`](../.tool-versions) (Terraform, Helm, kubectl;
  OpenTofu, tflint, terraform-docs, kubeconform, shellcheck and actionlint for
  `make check`), in those versions and anywhere on the machine, plus `curl`, `jq`, `git`, `rsync`, GNU `make` 4.2 or later.

On Debian or Ubuntu:

```bash
sudo apt install -y libvirt-daemon-system libvirt-clients qemu-kvm vagrant curl jq git rsync make
sudo usermod -aG libvirt,kvm "$USER"    # log in again
sudo apt install -y vagrant-libvirt     # where the distribution packages the plugin, else:
# sudo apt install -y libvirt-dev ruby-dev gcc make && vagrant plugin install vagrant-libvirt
```

## Set up the checkout

```bash
cp .tool-paths.example .tool-paths      # then put in where each program is installed
make tools                              # checks their versions, makes .venv with Ansible, Molecule, linters, MkDocs
make deps                               # the locked Ansible collections and chart dependencies
make check                              # every static and render check
```

Every target is run like this, as plain `make` from any shell. The programs are those of `.tool-paths`, not those on your `PATH`, and none is
installed for you ([how it works](development.md#running-anything)).

## Run the flow

```bash
make test-management test-workload-lxc
```

It starts the VM (`make vm-up`), prepares it (a router that advertises the
external IPv6 prefix, a client behind it) and runs
[`tests/playbooks/management.yml`](../tests/playbooks/management.yml) twice (the second
time nothing may change), then the Terraform roots of the test cluster `lab-default`, twice as
well. It verifies nodes, addresses and routes, the pivot, external reachability of VIPs and
NodePorts, and the destroy of `lab-default`. Follow a long run in a log:

```bash
make test-management > .cache/management.log 2>&1 &
tail -f .cache/management.log
```

## Look around

`mgmt-1` stays up after the run; `lab-default` was destroyed by the verify.

```bash
export KUBECONFIG=$PWD/.artifacts/mgmt.kubeconfig
kubectl get clusters,machines -A
make deploy-workload                    # lab-default again: its cluster root, then its add-on root
(umask 077; mkdir -p .artifacts/clusters; TF_WORKSPACE=lab-default \
  terraform -chdir=tests/fixtures/terraform/workload/addons output -raw kubeconfig > .artifacts/clusters/lab-default.kubeconfig)
kubectl --kubeconfig .artifacts/clusters/lab-default.kubeconfig get nodes
make -C tests/vagrant/debian13 ssh      # a shell on the VM: sudo lxc list --project capi-lab
```

`.artifacts/` holds the kubeconfigs and `handoff.json`, all mode 0600. The test clusters share
the roots in `tests/fixtures/terraform/workload/`; a deployment gives each cluster
roots of its own, as [`examples/example-a`](../examples/example-a/README.md) does.

## Other runs

| Command | What it runs |
|---|---|
| `make test-substrate` | roles `host` and `lxd` on a new VM |
| `make test-day2` | scaling, worker groups, host ports, another external prefix |
| `make test-upgrade` | both clusters one minor version up, under load (a new VM) |
| `make test-workload-vm`, `make test-ceph` | virtual machines, Ceph: 60 GiB of memory, nested KVM; on a VM created by them (`make vm-destroy` first) |
| `make test-suite SUITE="day2 repair" JOBS=2` | [suites](development.md#suites) of scenarios side by side, each on a VM of its own |
| `make example-up` | a complete deployment repository, `examples/example-a`, on a VM of 60 GiB |
| `make -C tests/molecule day2-converge` | one action of a scenario: `prepare`, `converge`, `idempotence`, `verify`, `destroy` |

Every scenario and what it shows: [development](development.md#test-harness).

## Tear down

```bash
make destroy-workload                   # the workload cluster (add-on root, then cluster root)
make vm-destroy                         # the VM, then everything `make clean` removes
make clean                              # only the runner side: .artifacts/, Terraform state, Molecule state
```

`make vm-reboot` reboots the VM and waits until it answers again. `make help`
lists every target.

## When it does not work

- `make vm-up` names the missing piece: Vagrant, the plugin, `/dev/kvm`, or
  libvirt.
- A run that hangs: watch the machines (`kubectl get machines -A` with the
  kubeconfig of the cluster that manages them) and the controllers' logs.
- More in [troubleshooting](troubleshooting.md); the harness itself is
  described in [development](development.md#test-harness).
