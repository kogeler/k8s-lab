# Alertmanager: what vmalert finds is grouped here, muted where another alert explains it, and sent. The operator makes it from one object;
# the routes are in the values.

locals {
  # The operator has a default of its own, which is an older one.
  alertmanager_version = "v0.35.1"

  # Of vmalert and of Alertmanager. A budget for the only replica would block every drain.
  alerting_budget = { for k, v in { podDisruptionBudget = { maxUnavailable = 1 } } : k => v if var.alerting_replicas > 1 }
}

# Helm does not wait for what the operator makes of an object; `make platform` does.
resource "helm_release" "alertmanager" {
  name      = "alertmanager"
  namespace = "victoria-metrics"
  chart     = "${path.module}/charts/extra-objects"

  values = [
    file("${path.module}/helm-values-alertmanager.yaml"),
    yamlencode({ objects = { alertmanager = { spec = merge({
      replicaCount = var.alerting_replicas
      image        = { tag = local.alertmanager_version }
      # What a notification links to; people see Alertmanager in Grafana.
      externalURL = local.grafana_url
      storage = { volumeClaimTemplate = { spec = {
        resources = { requests = { storage = var.storage.alerts } }
      } } }
    }, local.alerting_budget) } } }),
  ]

  depends_on = [helm_release.victoria_metrics_operator]
}
