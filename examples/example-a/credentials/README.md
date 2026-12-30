# Credentials

The playbook, `make addons` and `make platform` write here, on the machine that runs them; Git ignores
everything but this page.

| File | What |
|---|---|
| `mgmt.kubeconfig` | admin of `mgmt-1` |
| `handoff.json` | what the roots of OpenTofu need to know of the host and `mgmt-1` |
| `lab-a.kubeconfig` | admin of the workload cluster |
| `lab-a-ca.crt` | the CA of its internal services, to import into a browser: no secret |
| `backup/<cluster>/` | etcd snapshots, one before every upgrade; each holds every Secret of its cluster |

Keep a copy somewhere safe: `mgmt.kubeconfig`, the state
(`terraform/clusters/*/*/terraform.tfstate`) and, apart from it, the state's passphrase are what a lost runner costs you.
Nothing in this directory is encrypted: keep it on an encrypted disk.
