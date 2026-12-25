# Credentials

The playbook and `make addons` write here, on the machine that runs them; Git ignores
everything but this page.

| File | What |
|---|---|
| `mgmt.kubeconfig` | admin of `mgmt-1` |
| `handoff.json` | what the Terraform roots need to know of the host and `mgmt-1` |
| `lab-a.kubeconfig` | admin of the workload cluster |
| `backup/<cluster>/` | etcd snapshots, one before every upgrade; each holds every Secret of its cluster |

Keep a copy somewhere safe: `mgmt.kubeconfig` and the Terraform state
(`terraform/clusters/*/*/terraform.tfstate`) are what a lost runner costs you.
