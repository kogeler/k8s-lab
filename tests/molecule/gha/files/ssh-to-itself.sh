#!/usr/bin/env bash
# The runner reaches itself over SSH as the harness reaches the test VM: under the name `host` of
# the SSH config $1, with a key of its own. A local connection is not the same: modules then read
# files of root's as the user.
set -euo pipefail
config=$1
key=$HOME/.ssh/k8slab

install -d -m 0700 "$HOME/.ssh"
[ -e "$key" ] || ssh-keygen -q -t ed25519 -N '' -C k8slab -f "$key"
command -v sshd >/dev/null || [ -x /usr/sbin/sshd ] || sudo apt-get install --yes --no-install-recommends openssh-server
# Not in the home directory, whose mode sshd may object to.
sudo install -m 0644 "$key.pub" /etc/ssh/k8slab.keys
echo 'AuthorizedKeysFile .ssh/authorized_keys /etc/ssh/k8slab.keys' | sudo tee /etc/ssh/sshd_config.d/00-k8slab.conf >/dev/null
sudo systemctl restart ssh.service

mkdir -p "$(dirname "$config")"
cat >"$config" <<EOF
Host host
  HostName 127.0.0.1
  User $(id -un)
  IdentityFile $key
  IdentitiesOnly yes
  StrictHostKeyChecking no
  UserKnownHostsFile /dev/null
  LogLevel ERROR
EOF
[ "$(ssh -n -F "$config" -o BatchMode=yes host sudo -n id -u)" = 0 ]
