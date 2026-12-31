#!/bin/sh
# Run by the Job openbao-config: again changes nothing. It never sees a value: the workflow `generate` makes and stores it.
set -eu
cd /config

# OpenBao is ready before its own first set-up has ended.
login() { bao write -field=token auth/kubernetes/login role=openbao-config jwt=@/var/run/secrets/openbao/token; }
n=0
until BAO_TOKEN=$(login 2>/tmp/error); do
  n=$((n + 1))
  if [ "$n" -ge 60 ]; then cat /tmp/error >&2; exit 1; fi
  sleep 2
done
export BAO_TOKEN

# exists <secret>: 0 when it is there, 1 when it is not, the end of the Job when OpenBao gave no answer.
exists() {
  if said=$(bao read -field=current_version "kv/metadata/$1" 2>&1); then return 0; fi
  case "$said" in *"No value found"*) return 1 ;; esac
  echo "$said" >&2
  exit 1
}

if ! said=$(bao secrets enable -path=kv -version=2 kv 2>&1); then
  case "$said" in *"already in use"*) ;; *) echo "$said" >&2; exit 1 ;; esac
fi

for f in password.*; do
  bao write "sys/policies/password/${f#password.}" "policy=@$f" >/dev/null
done
bao write sys/workflows/manage/generate workflow=@generate.hcl >/dev/null

while read -r namespace; do
  bao policy write "app-$namespace" - >/dev/null <<POLICY
path "kv/data/$namespace/*" {
  capabilities = ["read"]
}
POLICY
  bao write "auth/kubernetes/role/app-$namespace" bound_service_account_names=app-secrets \
    "bound_service_account_namespaces=$namespace" audience=openbao "token_policies=app-$namespace" \
    token_ttl=10m token_max_ttl=10m >/dev/null
done < namespaces

while read -r secret policy; do
  if exists "$secret"; then
    echo "$secret: there already"
    continue
  fi
  # cas=0: only where there is nothing yet.
  if said=$(bao write sys/workflows/execute/generate "secret=$secret" "policy=$policy" cas=0 2>&1); then
    echo "$secret: generated"
  elif exists "$secret"; then
    echo "$secret: there already"
  else
    echo "$said" >&2
    exit 1
  fi
done < secrets
