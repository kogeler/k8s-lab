name = "lab-a"

# The zone of the internal services: argocd.infra.lab.arpa, grafana.infra.lab.arpa. No DNS needs to know it.
domain = "infra.lab.arpa"

# The same in ../cluster (ingress_proxy.target_address), and in the internal range of ../addons.
address = "10.91.0.200"

# The port of the host, as in ../cluster (ingress_proxy.ports).
port = 10443

# Examples, and public ones. On a server of your own delete both lines and give the passwords in the environment,
# as TF_VAR_argocd_admin_password and TF_VAR_grafana_admin_password, from where the state's passphrase comes from.
argocd_admin_password  = "example-argocd-not-a-secret"
grafana_admin_password = "example-grafana-not-a-secret"

# On four volumes of 100 GiB Ceph holds about 130 GiB with its three copies, and stops all writes when it is full.
# This adds up to 85: 3 × 10 for metrics, 5, 30 for logs, 10, 10.
storage = {
  metrics           = "10Gi"
  metrics_retention = "30d"
  metrics_buffer    = "5Gi"
  logs              = "30G"
  logs_retention    = "30d"
  logs_buffer       = "10Gi"
  grafana_db        = "10Gi"
}
