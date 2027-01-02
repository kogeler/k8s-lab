# Agent guide

The short working context for coding agents: what the project is, the rules
that do not bend, and where each topic is documented. It routes; the linked
pages own the details.

## The project

`k8s-lab` ships building blocks for Kubernetes on one Debian or Ubuntu host:
six Ansible roles, Helm charts, Terraform modules, the upgrade gate, reference
playbooks, an example deployment and a Molecule + Vagrant + libvirt harness. Nodes are unprivileged LXC
system containers or, in a workload cluster that asks for them, virtual machines
(LXD); Cluster API with CAPN manages them. A transient k3s
bootstrap cluster creates `mgmt-1`, which takes over through a mandatory pivot
and then manages itself; workload clusters are created through two Terraform
roots each (the cluster, then its add-ons). Deployments — inventories,
secrets, variables, state backends — live in their own repositories.

## Where things are

| Topic | Page |
|---|---|
| Model, flow, ownership, network, checks, limitations | [doc/architecture.md](doc/architecture.md) |
| Why it is built this way | [doc/decisions/](doc/decisions/README.md) |
| Local harness, conventions, CI, definition of done | [doc/development.md](doc/development.md) |
| Real-host deployment | [doc/deploy.md](doc/deploy.md), [examples/example-a](examples/example-a/README.md) |
| Common variables | [doc/variable-contract.md](doc/variable-contract.md) |
| Day-2 procedures | [doc/runbooks/](doc/runbooks/README.md) |
| Failure modes | [doc/troubleshooting.md](doc/troubleshooting.md) |
| Inputs, values, versions (generated) | [doc/reference/](doc/reference/roles.md) |
| Open work | [ROADMAP.md](ROADMAP.md) |

The code is the truth for what is implemented; the decision records for why.

## Rules that do not bend

- No scenario describes somebody's machine, and no real value enters `examples/`.
- No real inventories, host variables, secrets, tfvars, production Terraform
  roots or deployment playbooks in this repository. The reference playbooks in
  `tests/playbooks/` are what deployments derive theirs from.
- A container is unprivileged — nodes, load balancers, the bootstrap instance. No
  privileged option, fallback or toggle. Virtual machines are the other node
  type of a workload cluster; `mgmt-1` is always containers with Calico.
- An upgrade without the gate does not happen: `tools/cluster_upgrade.py` runs
  before and after every change of a version or node template, for `mgmt-1` and
  for workload clusters. No input, flag or variable skips it. A cluster that does
  not pass is repaired first ([runbook](doc/runbooks/repair-cluster.md)).
- No upgrade loses confirmed data. Interruptions are measured, not judged.
- One flow: host → LXD → bootstrap cluster → providers → `mgmt-1` → checks →
  pivot → bootstrap removed → workload clusters. The pivot is not optional.
- One owner per cluster: Ansible owns the host, LXD, the bootstrap cluster and
  `mgmt-1` for its whole life; Terraform owns workload clusters. No operation on a
  cluster needs both tools; its network and disks of the host are made before it.
- Kubernetes objects come from Helm charts by default, the project's own from `charts/`. A manifest
  (`kubernetes_manifest`, `kubernetes.core.k8s`) is fine where the approach justifies it, and a comment next to it says
  why: CRDs that Helm would never upgrade, objects of `clusterctl`, the CAPN identity Secrets, whose key must not land
  in a Helm release record. No `kubectl apply -f` by hand.
- Templates of a ClusterClass are named after a hash of their spec; a change is
  a new template and a rollout, never an edit in place.
- Every cluster has an internal LXD network of its own, isolated by an ACL no input
  switches off: `mgmt-1` reaches a workload cluster's TCP 6443, nothing else passes
  between clusters or from one to the host.
- Network: `eth0` internal, dual-stack, the only default route, the only way
  between nodes; `eth1` external IPv6 for VIPs and NodePorts, every other port
  closed on it; replies to what arrives on `eth1` leave through `eth1`; the rules
  live in each node's own namespace. No template names the external prefix. The
  roles never write the host's firewall.
- A host its owner has prepared (LXD, bridge, volumes, sysctls) stays the owner's: the
  roles check it and change nothing of it but a listener that is too narrow.
- Every role guards itself: on a live, pivoted host it decides from the state
  whether it has work and never re-creates, restarts or re-addresses.
- The Terraform modules run with Terraform and OpenTofu: nothing only one of them knows. The example is for
  OpenTofu with an encrypted state; how a deployment keeps its passphrase is not this repository's.
- Common variables (`k8s_lab_*`) are read only as role-input defaults; a change
  updates [the contract](doc/variable-contract.md) and
  `tests/playbooks/group_vars/all.yml` in the same change (`make check`).
- Latest stable versions, verified upstream when pinned; binaries the host
  downloads are checksum-pinned and live under `/opt/capi-lab/bin`.

## Working

- Conventions per area (roles, charts, Terraform): [development](doc/development.md#conventions).
- An ordinary run is plain `make <target>`: no `uv run`, no activated environment, no `PATH` or other variable
  in front of it. The harness chooses the programs: the installed ones at the paths in `.tool-paths`, in the
  versions of `.tool-versions` ([how](doc/development.md#running-anything)). Only debugging may differ, and
  its result is no test result.
- **Install nothing on the machine you work on**: no package, binary or interpreter, no download of a tool into a
  cache or the checkout, no script that does it. `make` itself makes `.venv` from `uv.lock`, nothing else. A version that is
  missing: stop and say which, the machine's owner installs it. The steps of CI install what a job needs, there only.
- Drive the harness through `make` (`make help`): `make vm-up`, `make test-*`,
  `make deploy-workload`, `make destroy-workload`, `make vm-reboot`,
  `make vm-destroy`, `make clean`.
  `vm-destroy` and the `destroy-*` targets remove running infrastructure: only when the task needs it.
- **The stand of `example-a` stays up when the work is done**, of `make example-up` and of its suite: the VM and what is deployed in it, in the state the
  last success brought it to. Bringing it up is dear, and the maintainer goes on from there. Only when the maintainer asks for it in so many
  words is it removed (`example-down`, `vm-destroy`, `suites-destroy SUITE=example-a`); a next task that needs the room is no such word: ask.
- **What the work left behind** (`tmp/`, logs, scratch files, closed plans) is cleaned up on the same condition. The last report says what is left.
- What is tested together and on how large a VM is in `tests/suites.yml`: run it with `make test-suite
  SUITE=…` or `make test-all`, and choose only `JOBS`, how many VMs the machine takes at once. What is
  missing goes into that file and `scripts/test_suites.py`, not into a script of your own.
- Long runs go to a log you follow: `make test-day2 > .cache/day2.log 2>&1 &`.
  Watch the clusters too (machines, controller logs), not only the output.
- **Never run the `gha` scenario outside GitHub Actions**: not `make test-gha`,
  not `make -C tests/molecule gha-<action>`. It changes the machine it runs on;
  use the other `test-*` targets.
- A test passed only if it ran in this workspace; quote its recap.
- A plan is one file (`tmp/`, not in Git), always current. A new requirement of the maintainer is
  merged into it, not added as another layer: resolve what contradicts, drop what no longer
  holds, keep one structured, logical sequence. Update it before the code, also when you deviate
  on purpose. Before work starts it has a tracking table (task, status, what is left); follow it
  and update it at once, so that an interrupted agent goes on from the first open row.
- Done means the [definition of done](doc/development.md#done): `make check`, the
  scenarios of what changed, docs updated, generated pages
  regenerated, a `CHANGELOG.md` entry.
- Do not commit `.artifacts/`, `ansible/collections/`, `.vagrant/`, Molecule or
  Terraform state, or kubeconfigs.

## Commits and releases

Agents do not commit, push, tag or release unless the maintainer asks. A
release is tagged only after its `CHANGELOG.md` section is merged to `main`;
the GitHub release body is a verbatim copy of that section.
