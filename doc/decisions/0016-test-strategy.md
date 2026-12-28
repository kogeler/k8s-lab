# 0016. Tests follow the reference playbooks on a local VM; day-2 operations are executed runbooks

Status: Accepted, 2026-11-16, updated 2026-12-27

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
- There are two test hosts, and they differ on purpose
  ([side by side](../development.md#test-harness)). Containers share the host's kernel, so a new
  kernel can break the lab with nothing changed here:
    - locally, a Debian 13 VM that always runs the newest build of DKC Linux, Debian Sid's kernel. The
      aim is compatibility forward: a change of the kernel shows there months before the
      distributions have it, and what works there is unlikely to fail on an older kernel;
    - in CI, the GitHub Actions runner itself, Ubuntu 26.04 with its ordinary kernel, without a VM, for
      every suite it has room for: on pull requests that touch code, on `main`, nightly and on demand.

    Neither repeats the other: no local run on an ordinary kernel, no DKC kernel and no VM in CI.
- A check that fails on a new kernel is a defect of the lab: it is not skipped, given more time or
  made to depend on the version.
- Which scenarios share a test host, and the size of the local VM, are one file, `tests/suites.yml`:
  local runs and the jobs of CI come from it. The harness is driven only through `make`.
- The verifies look from outside: re-run safety (nothing re-created, each transient entry point
  alone a no-op), plans without a change, routing and NodePorts per node, each cluster's VIP from
  the host and from a client in another prefix.
- Every day-2 operation has a runbook ([runbooks](../runbooks/README.md)), drilled on the
  harness; its *Tested* line gives the date and what was not exercised.

## Consequences

- What the tests run is what a deployment runs: the roles, the modules, the charts.
- Accepted risk: a local run and a CI run of one scenario are not the same test, a result of one does not
  stand for the other. A new kernel is tested only when somebody runs the suites locally, and
  Debian with its own kernel not at all. In return there is no second pass over every suite and no
  virtual machine on a runner.
- The harness needs a machine with KVM, 64 GiB of memory for the scenarios with virtual machines
  among them; the whole set takes many hours, a pull request runs what its change touches.
- The external network is simulated on the test host (radvd on a veth pair, a client in a
  network namespace behind it); a real uplink and provider router stay untested.
- Runbooks are proven by one drill, not continuously. Not exercised, among others: an LXD
  channel change, the loss of `mgmt-1` as a whole, the control-plane rollout before
  certificate expiry; each runbook's *Tested* line names the rest.
