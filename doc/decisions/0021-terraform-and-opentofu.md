# 0021. The modules run with Terraform and OpenTofu; the example uses OpenTofu

Status: Accepted, 2026-12-29

## Context

The state of an add-on root holds a cluster's admin kubeconfig. Terraform writes it in the clear and
leaves its protection to the backend. OpenTofu encrypts state and plan files itself, wherever they are,
with a key from outside. The two languages have grown apart in places: an `encryption` block in a `.tf`
file is an error in Terraform, `override_during` in a test is one in OpenTofu, and one lock file cannot
serve both, as each has a registry of its own.

## Decision

- The modules use only what both have. No `.tofu` file in `terraform/modules/`; what is particular to one
  tool belongs to a root.
- `make check` runs the same module tests with both. The lines OpenTofu does not know are dropped in a copy.
- One suite with a workload cluster, `workload-lxc`, runs with OpenTofu and an encrypted state, the others
  with Terraform: both are covered end to end, in CI too, and nothing takes longer.
- `examples/example-a` is for OpenTofu: `encryption.tofu` in each root, `enforced`, OpenTofu's lock files.
- The passphrase is an environment variable and nothing more. The repository knows no secret manager: any
  that can start a command with an environment works ([runbook](../runbooks/state-encryption.md)).

## Consequences

- A deployment chooses its tool per root. A state goes from Terraform to OpenTofu as it is, and back only
  after it has been decrypted.
- Whoever loses the passphrase loses the state.
- How a deployment keeps its passphrase is its own and not tested here; the tests use one that is no secret.
- Encryption ends at the state: kubeconfigs and etcd snapshots on the runner need an encrypted disk.
