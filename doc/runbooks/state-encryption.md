# The encrypted state

OpenTofu encrypts the state and saved plans of a workload cluster's roots; Terraform cannot. The add-on
root's state holds the cluster's admin kubeconfig. [`examples/example-a`](../../examples/example-a/README.md#the-state)
is encrypted from its first apply: `encryption.tofu` in both roots, with a passphrase from the environment,
`TF_VAR_state_passphrase`.

## When to use

- To hand the passphrase over from a secret manager.
- To encrypt a state that exists, change the passphrase, or go back to Terraform.

## The passphrase

16 characters or more, the same or another for each root. Make it once:

```bash
openssl rand -base64 32
```

Keep a copy away from the runner. **Without the passphrase a state is lost.** The clusters run on, but
OpenTofu knows nothing of them any more: every release would have to be imported (`tofu import`) into a
new state.

OpenTofu only reads the environment, so anything that starts a command with an environment will do.
With [SOPS](https://getsops.io/), whatever kind of key it is set up with:

```bash
sops edit secrets.env   # one line: TF_VAR_state_passphrase=<passphrase>
sops exec-env secrets.env 'tofu -chdir=<root>/cluster apply'   # decrypted for this command alone
```

`secrets.env` is encrypted and may be in Git. Everything that reads the state needs the passphrase, `tofu
output` and `tofu destroy` too; `tofu validate` and the playbooks do not. In the example the command is a
target of its `Makefile`, or several, for one decryption. For a key service
that never hands the key out, replace the key provider in `encryption.tofu`:
[OpenTofu's list](https://opentofu.org/docs/language/state/encryption/#key-providers).

What stays readable on the runner: the kubeconfigs and `handoff.json` in `k8s_lab_artifacts_dir`
(`credentials/` of the example) and the etcd snapshots in `backup_dir`, which hold every Secret of a
cluster. Keep them on an encrypted disk.

## Preconditions

`tofu plan` of the root shows no change, and there is a copy of its state. Each of the changes below is one
root at a time.

## Steps — encrypt a state that exists

A state of Terraform or of OpenTofu.

1. Add `encryption.tofu` of the example to the root and, for this one apply, let its `state` block read
   plain states too, without `enforced`, which forbids it:

   ```hcl
   method "unencrypted" "plain" {}
   state {
     method = method.aes_gcm.state
     fallback {
       method = method.unencrypted.plain
     }
   }
   ```

2. `tofu init`, then `tofu apply`. It writes the state encrypted, also when nothing else changes.
3. Put the `state` block of the example back and remove `method "unencrypted"`.
4. Delete the plain copies: `terraform.tfstate.backup`, old versions in the backend.

## Steps — change the passphrase

The state names the key provider that encrypted it, so the new passphrase gets a provider and a method with
new names.

1. In `encryption.tofu` rename `passphrase` to `passphrase_2` and `state` to `state_2` (provider, method and
   every reference). Add the old ones as the fallback:

   ```hcl
   key_provider "pbkdf2" "passphrase" {
     passphrase = var.state_passphrase_old
   }
   method "aes_gcm" "state" {
     keys = key_provider.pbkdf2.passphrase
   }
   state {
     method   = method.aes_gcm.state_2
     enforced = true
     fallback {
       method = method.aes_gcm.state
     }
   }
   ```

   and declare the variable `state_passphrase_old` like `state_passphrase`.
2. `tofu init` and `tofu apply` with the new passphrase in `TF_VAR_state_passphrase` and the old one in
   `TF_VAR_state_passphrase_old`.
3. Remove the old provider, method, variable and the `fallback`.

Old copies of the state still open with the old passphrase. When that one has leaked, replace what the
state holds as well: the cluster's credentials.

## Steps — back to Terraform

1. In `encryption.tofu` add `method "unencrypted" "plain" {}`, and let `state` write it and read the
   encrypted one, without `enforced`:

   ```hcl
   state {
     method = method.unencrypted.plain
     fallback {
       method = method.aes_gcm.state
     }
   }
   ```

2. `tofu init` and `tofu apply`. The state is plain from now on.
3. Remove `encryption.tofu`, `.terraform/` and `.terraform.lock.hcl`; `terraform init`.

## Verify

```bash
tofu -chdir=<root>/addons plan -detailed-exitcode     # exit code 0
grep -c encrypted_data <root>/addons/terraform.tfstate   # 1, or 0 when it is plain; for a state in a file
```
