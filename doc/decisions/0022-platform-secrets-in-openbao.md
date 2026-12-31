# 0022. OpenBao makes the secrets of the example's platform

<!-- run in examples/example-a -->

Status: Accepted, 2026-12-30

## Context

The platform of `examples/example-a` needs passwords and keys: two logins, a session key, Redis, a database, the key Grafana encrypts with.
As inputs of OpenTofu they would be in its state and in Helm's release records, and the owner of a deployment would have to make and
keep each. Kubernetes has no place that generates, versions and hands them out.

## Decision

- **One secret comes from outside**: the unseal key of OpenBao, from the environment, like the passphrase of the state. It is a random key in the
  tests, another one each time.
- **What may be any random value is generated inside OpenBao**, by a workflow that stores it and returns nothing. The Job that calls it
  can create a secret, and neither read nor replace one. What an operator issues together with its object stays the operator's: the keys of a
  bucket, certificates.
- **External Secrets writes the Secrets**, when an object of its own changes or a Secret is not what it was. Each namespace has an account
  that reads its own part of OpenBao. The applications never talk to OpenBao and run on without it.
- **One replica on a volume of Ceph**, without a disruption budget, sealed with the static key. Three would survive the loss of a node without a pause,
  and nothing waits during that pause.
- **OpenBao sets up only its logins by itself** (`initialize`), which cannot be repeated on a storage that exists. Everything else is a Job, which can.
- **The unseal key is written as a manifest with a write-only attribute** ([0008](0008-helm-charts-only.md)): it is in no state, plan or release.
- **Snapshots go to the runner**, next to those of etcd, after every `make platform` and every change of a secret.

## Consequences

- A deployment is started with two values, passphrase and unseal key, and its other secrets are never seen by whoever installs it.
- Who administers the cluster can read everything, the unseal key included. The design protects disks, snapshots, the repository and the
  state.
- Losing OpenBao's volume breaks nothing at once. Generating again would: another key for Grafana's database. The
  [runbook](../runbooks/openbao.md) restores first.
- The root needs OpenTofu 1.11 for write-only attributes.
- One Pod more has a right on every Secret of the cluster: the controller of External Secrets.
