# Contributing

k8s-lab ships reusable roles, charts and modules; a deployment's inventory,
secrets, variables and Terraform state live in its own repository. The
[development guide](doc/development.md) has the layout, the conventions, the
harness and the definition of done; the [decision records](doc/decisions/README.md)
say why things are the way they are.

## Before opening a pull request

```bash
cp .tool-paths.example .tool-paths                            # once: where the programs are installed
make deps
make check                 # the Lint workflow runs the same
make suites                                                   # what is tested together, on which VM
make test-suite SUITE="substrate substrate-prepared" JOBS=2   # a role changed
make test-suite SUITE="workload-lxc isolation day2" JOBS=3    # charts, modules, playbooks, the harness
```

Plain `make` is all it takes: the harness [chooses its programs itself](doc/development.md#running-anything).
Quote the summary of the runs in the pull request. The `e2e` workflow runs
every suite that fits on GitHub Actions runners (`make test-gha`), which changes the machine
it runs on and refuses to run anywhere else. Which scenarios a change needs:
[done](doc/development.md#done).

A pull request also updates the docs of what it changes, regenerates the
generated pages, and adds an entry under `## [Unreleased]` at the top of
`CHANGELOG.md`, creating the heading when it is missing
([done](doc/development.md#done)).

## Scope

| Welcome | Out of scope |
|---|---|
| Fixes in the roles, charts, modules and harness | Site-specific inventories, secrets, variables |
| Documentation fixes | Privileged containers, in any form |
| Tests for existing behavior | Manifests where a Helm chart would do |
| Items of the [roadmap](ROADMAP.md), after the design is agreed in an issue | Rules in the host's firewall |

A change of architecture comes with a new [decision record](doc/decisions/README.md).

## Reporting issues

Open a GitHub issue with what you ran (commit, role, chart or module, `make`
target), what happened (logs, `terraform plan`, the Molecule failure, the
output of `scripts/collect-diagnostics.sh`) and what you expected. Security
issues: [SECURITY.md](SECURITY.md).
