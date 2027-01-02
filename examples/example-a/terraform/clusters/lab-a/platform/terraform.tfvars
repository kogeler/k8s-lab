name = "lab-a"

# The zone of the internal services: argocd.infra.lab.arpa, grafana.infra.lab.arpa. No DNS needs to know it.
domain = "infra.lab.arpa"

# The same in ../cluster (ingress_proxy.target_address), and in the internal range of ../addons.
address = "10.91.0.200"

# The port of the host, as in ../cluster (ingress_proxy.ports).
port = 10443

# No password is here: OpenBao makes them. Its own key comes from the environment, TF_VAR_openbao_unseal_key, and is written into
# the cluster once; another key needs another number here and more steps than that (doc/runbooks/openbao.md of k8s-lab).
openbao_unseal_key_revision = 1

# On four volumes of 100 GiB Ceph holds about 130 GiB with its three copies, and stops all writes when it is full.
# This adds up to 88: 3 × 10 for metrics, 5, 30 for logs, 10, 10, 2, 1 for each Alertmanager.
storage = {
  metrics           = "10Gi"
  metrics_retention = "30d"
  metrics_buffer    = "5Gi"
  logs              = "30G"
  logs_retention    = "30d"
  logs_buffer       = "10Gi"
  grafana_db        = "10Gi"
  openbao           = "2Gi"
  alerts            = "1Gi"
}

# vmalert, which evaluates the rules, and Alertmanager, which sends what they find: one of each. Two of each watch one another
# and are on different nodes (ALERTING.md).
alerting_replicas = 1

# The rules are files: alerts/platform/ has those of the example, alerts/custom/ is yours. A name here leaves one of the example's out.
alerts_disabled = []
