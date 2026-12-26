# 0016. Tests follow the reference playbooks on a local VM; day-2 operations are executed runbooks

Status: Accepted, 2026-11-16, updated 2026-12-25

## Context

The roles change a real host: packages, kernel modules, systemd-networkd, a block device, LXD.
The flow builds two clusters, pivots, then adds a third through Terraform. Lint proves little
about that. Scenarios per role miss what the roles do together; a workload cluster installed
by anything but the Terraform roots leaves the modules untested; an operation that is only
described (an upgrade, a rotation, a recovery) is not known to work.

## Decision

- Static and render checks are one target, `make check`: linters, the variable contract,
  `terraform test` with mocked providers, `helm template` into kubeconform, the class-name
  check, `mkdocs build --strict`. CI runs it on every push and pull request.
- Molecule scenarios are atomic: each shows one property of the system, named after it
  ([list](../development.md#test-harness)), and says so when it fails. What they run is what a deployment runs: the
  reference playbooks and the two Terraform roots, never a step of their own that stands in
  for one. A scenario takes `mgmt-1` as it finds it and removes its own workload clusters, so
  scenarios share a test host and each also runs alone.
- `substrate` and `bootstrap` also pass with `tests/playbooks/alt-vars.yml`, a second value for
  every name, address, port and path. No test describes somebody's machine: a complete
  deployment is an example ([0001](0001-single-host-reusable-building-blocks.md)), run by hand on the test host.
- The scenarios that change a cluster do it under an application that must survive: no
  confirmed record lost, no object lost or re-created. Interruptions are measured, not judged.
- The local test host is a Debian 13 VM under Vagrant and libvirt (12 GiB and 8 vCPUs by
  default, 60 GiB and 20 for the scenarios with virtual machines, which run nested), driven only through `make` (`vm-up`, `test-*`, `vm-destroy`).
- The verifies look from outside: re-run safety (nothing re-created, each transient entry point
  alone a no-op), plans without a change, routing and NodePorts per node, each cluster's VIP from
  the host and from a client in another prefix.
- In CI every scenario a runner has room for runs with a GitHub Actions `ubuntu-26.04` runner as
  the host, without a VM: in parallel jobs, each on a runner of its own, on pull requests that
  touch code, on `main`, nightly and on demand. The `gha` scenario makes the runner the test host;
  it rewrites its swap, disks and network, so `make test-gha` and its playbook refuse to run
  anywhere else. The scenarios with virtual machines (60 GiB) and `storage` (disk) stay local.
- Every day-2 operation has a runbook ([runbooks](../runbooks/README.md)), drilled on the
  harness; its *Tested* line gives the date and what was not exercised.

## Consequences

- What the tests run is what a deployment runs: the roles, the modules, the charts.
- The harness needs a machine with KVM, 64 GiB of memory for the scenarios with virtual machines
  among them; the whole set takes many hours, a pull request runs what its change touches.
- The external network is simulated on the test host (radvd on a veth pair, a client in a
  network namespace behind it); a real uplink and provider router stay untested.
- Runbooks are proven by one drill, not continuously. Not exercised, among others: an LXD
  channel change, the loss of `mgmt-1` as a whole, the control-plane rollout before
  certificate expiry; each runbook's *Tested* line names the rest.
