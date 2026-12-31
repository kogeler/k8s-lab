# OpenBao of the example's platform

<!-- run in examples/example-a -->

[`examples/example-a`](../../examples/example-a/README.md#the-secrets) keeps the passwords and keys of its platform in
OpenBao, one replica on a volume of Ceph, which unseals itself with a key from the runner's environment,
`TF_VAR_openbao_unseal_key`. Its commands run in the example's directory, with the kubeconfig of the workload cluster in `$KUBECONFIG`
for `kubectl`.

## When to use

- OpenBao has lost its volume, or holds something wrong: restore a snapshot.
- The cluster is made again and shall keep its passwords.
- The first `make platform` broke off, and OpenBao does not start.
- Another unseal key, as a routine or because the old one has leaked.
- A change of OpenBao that no `make` target does.
- Kubernetes logins to OpenBao no longer work.

## Preconditions

`TF_VAR_state_passphrase` and `TF_VAR_openbao_unseal_key` in the environment. For a restore a snapshot,
`credentials/backup/<cluster>/openbao-<time>.snap`, and the unseal key of its time: a snapshot opens with no other.

## Steps — any command as administrator

```bash
./openbao.sh lab-a bao kv list -mount=kv argocd
./openbao.sh lab-a bao kv metadata get -mount=kv argocd/admin-password
```

There is no password of an administrator and no root token: each call makes a token of the ServiceAccount
`openbao-admin` that lives ten minutes. Whoever administers the cluster administers OpenBao. A command that prints a value
prints it to your terminal. `make openbao-snapshot` after a change.

## Steps — restore a snapshot in the same cluster

The applications run on with the Secrets they have. **Restore before anything else**: do not rotate a secret, and do not touch the
release `openbao-config`, while OpenBao is empty. It would generate new values, among them another `secret-key`, with
which Grafana cannot read what its database holds encrypted.

1. Only when the volume is lost or broken: a new one. OpenBao sets itself up on it, empty, with the same key from the Secret in the cluster.

   ```bash
   kubectl -n openbao delete pvc data-openbao-0 --wait=false
   kubectl -n openbao delete pod openbao-0
   kubectl -n openbao wait pod/openbao-0 --for=condition=Ready --timeout=300s
   ```

2. The snapshot in its place:

   ```bash
   make openbao-restore FILE=credentials/backup/lab-a/openbao-<time>.snap
   ```

3. `make platform`: no change. A secret rotated after the snapshot is the old one again in OpenBao, and still the new one in the cluster:
   rotate it once more.

## Steps — restore into a cluster made again

OpenBao first, with what it held; then the platform, which finds every secret there and makes none. Nothing has to be rotated.

1. The cluster, without its platform. Ceph's volumes of the old one are [emptied](ceph.md#before-a-new-cluster-on-the-same-disks) before,
   or Ceph stays without OSDs and `make addons` ends in its gate:

   ```bash
   make cluster addons
   ```

2. OpenBao alone and what it needs, with the unseal key of the snapshot and its number in `platform/terraform.tfvars`:

   ```bash
   tofu -chdir=terraform/clusters/lab-a/platform init
   tofu -chdir=terraform/clusters/lab-a/platform apply -target=helm_release.openbao
   ```

3. The snapshot, then all the rest:

   ```bash
   make openbao-restore FILE=credentials/backup/lab-a/openbao-<time>.snap
   make platform
   ```

   The log of the Job says `there already` for each secret: `kubectl -n openbao logs -l job-name --tail=20`.

**When `make platform` came first**, the applications run with values of their own. Restore the snapshot, then:

```bash
kubectl annotate externalsecrets -A --all --overwrite "k8s-lab/refresh=$(date +%s)"
kubectl get externalsecrets -A      # LAST SYNC: seconds ago
```

and for each secret what the table in the example's README says about a rotation. `secret-key` is the old one again as well: restart Grafana;
a password or token entered in Grafana itself in between has to be entered again.

## Steps — another unseal key

OpenBao needs both keys until what it holds is under the new one.

1. The new key and the old one into the environment, the new number into `platform/terraform.tfvars`:

   ```bash
   export TF_VAR_openbao_unseal_key_previous=$TF_VAR_openbao_unseal_key
   export TF_VAR_openbao_unseal_key=$(openssl rand -base64 32)      # keep it, away from the runner
   ```

   ```hcl
   openbao_unseal_key_revision = 2
   openbao_unseal_key_change   = true
   ```

2. `make platform`: OpenBao starts again and knows both.
3. `make openbao-rewrap`. **Without it OpenBao does not unseal after the next step**: it goes on using the old key for what is there.
   It ends with a snapshot, the first one that opens with the new key.
4. Take `openbao_unseal_key_change` out again, `unset TF_VAR_openbao_unseal_key_previous`, `make platform`.

Older snapshots open with the old key only: keep it as long as them. When it has leaked, delete them, and rotate every secret
(`make secret-rotate`): who has the key and a snapshot has them all.

If OpenBao stays sealed after step 4 (`unknown key id for data` in its log), set `openbao_unseal_key_change` to true again and go back to
step 2.

## Steps — the first set-up broke off

OpenBao sets itself up once, on empty storage (`initialize` in `openbao.hcl.tftpl`). When that fails, or the Pod dies meanwhile, it never starts on
this volume again, not with a corrected configuration either: `openbao-0` restarts again and again, and `make platform` ends after 15 minutes
with `context deadline exceeded`.

```bash
kubectl -n openbao logs openbao-0 -c openbao --previous | grep self-initialization
```

`self-initialization failed: …` is this case: no secret has been stored yet, and the volume can go. **Without this line do not delete it**: any
other reason, a wrong unseal key for example, is on a volume that may hold everything.

1. The first start says which request failed. If its log is gone, Loki has it; or do step 2 and read it on the next try. Correct the configuration.
2. The release and the volume. The release too: a new volume under the old configuration would break the same way, and `make platform`
   does not install over a release that an interrupted run has left behind.

   ```bash
   helm uninstall openbao -n openbao --wait
   kubectl -n openbao delete pvc data-openbao-0
   ```

3. `make platform`.

The Job of `openbao-config` runs again when its description changes. By hand, after a new empty start that is meant:

```bash
make platform TF_ARGS="-replace=helm_release.openbao_config"
```

## Steps — Kubernetes logins do not work

For this case recovery keys, made while everything works and kept away from the cluster; there are none by default:

```bash
./openbao.sh lab-a bao operator rotate-keys -init -target=recovery -key-shares=1 -key-threshold=1
```

They make a root token through endpoints that are off by default. In `openbao.hcl.tftpl`, in the listener on 8200, for as long as it takes:

```hcl
disable_unauthed_generate_root_endpoints = false
```

`make platform`, then on the runner, with `bash`, `jq` and `python3`. The commands `bao operator generate-root` do not serve here: they want a token.

```bash
read -rs KEY      # the recovery key
api() { kubectl -n openbao exec -i openbao-0 -c openbao -- sh -c \
  'wget -qO- --no-check-certificate --post-data="$(cat)" https://127.0.0.1:8200/v1/sys/generate-root/$0' "$1"; }
begun=$(echo '{}' | api attempt)
ended=$(jq -c --arg key "$KEY" '{key: $key, nonce: .nonce}' <<<"$begun" | api update)
export BAO_TOKEN=$(python3 -c 'import base64, json, sys
begun, ended = map(json.loads, sys.stdin)
token = base64.b64decode(ended["encoded_token"] + "==")
print("".join(chr(a ^ ord(b)) for a, b in zip(token, begun["otp"])))' <<<"$begun"$'\n'"$ended")
printf %s "$BAO_TOKEN" | kubectl -n openbao exec -i openbao-0 -c openbao -- sh -c \
  'BAO_TOKEN=$(cat) exec bao read auth/kubernetes/config'
```

Repair the login the same way, `bao token revoke -self` with the root token, take the line out, `make platform`.

## Verify

```bash
kubectl -n openbao exec openbao-0 -c openbao -- bao status      # Sealed: false
kubectl get externalsecrets -A                                  # every one Ready
make -s secret-show APP=argocd NAME=admin-password | wc -c      # 49
```

Argo CD and Grafana take the passwords `make secret-show` prints.

## Rollback

A restore: `make openbao-restore` with the snapshot taken before it, if OpenBao still answered. The unseal key: until step 4 the number and the
flag back, with the old key as `TF_VAR_openbao_unseal_key`, unless step 3 was done.

## Tested

2026-12-30 and 31, the platform of `examples/example-a` on the harness, OpenBao 2.7.4.

- Volume deleted: OpenBao was up and empty after 21 seconds, the restore took 7 more; all six values were the ones before, the ExternalSecrets
  ready, both logins worked. The applications were not touched.
- Unseal key from number 1 to 2 with the steps above: values unchanged, only the new key left in the cluster. Without step 3, in a container on
  the runner: OpenBao stays sealed after step 4, and unseals again with both keys.
- The emergency login, in a container on the runner with the same version: refused with the default of the listener, a root token with the line
  above.
- The Job after a new line in its description: one new secret, the others untouched.
- `lab-a` destroyed, its Ceph volumes emptied, made again, the snapshot restored before the platform: OpenBao was up 53 seconds after `apply`,
  the restore took 7, `make platform` 5 minutes. All six values were the ones before, the next `make platform` changed nothing, and
  `make -C tests/examples verify` passed. Without emptied volumes Ceph had no OSD.
- The first set-up broken by a request that fails: the log as above, `make platform` ended in the timeout, its release was in the cluster and not
  in the state. The steps above, and the platform was up after 135 seconds.
- A process killed while it set itself up, in a container on the runner: the same line in its log, the same end.
- The snapshot restored after `make platform` into a platform with other values: with the commands above all six were the old ones, both logins
  and Grafana's data sources worked, `verify` passed.
