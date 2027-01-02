# vmalert: evaluates the rules (helm-alerts.tf) against the metrics and hands what is true to every Alertmanager.

locals {
  # Where a notification links to: the query of its rule in Grafana, for the last hour. Encoded, as a chat breaks a link at the first quote;
  # vmalert puts the query in.
  alert_query = replace(urlencode(jsonencode({ a = {
    datasource = "victoriametrics"
    queries    = [{ refId = "A", expr = "QUERY" }]
    range      = { from = "now-1h", to = "now" }
  } })), urlencode("\"QUERY\""), "{{ .Expr|jsonEscape|queryEscape }}")
}

resource "helm_release" "vmalert" {
  name      = "vmalert"
  namespace = "victoria-metrics"
  chart     = "${path.module}/charts/extra-objects"

  values = [
    file("${path.module}/helm-values-vmalert.yaml"),
    yamlencode({ objects = { alert = { spec = merge({
      replicaCount = var.alerting_replicas
      image        = { tag = local.victoria_metrics_version }
      # In a chat of several clusters: whose alert it is.
      externalLabels = { cluster = var.name }
      extraArgs = {
        "external.url"          = local.grafana_url
        "external.alert.source" = "explore?schemaVersion=1&orgId=1&panes=${local.alert_query}"
      }
    }, local.alerting_budget) } } }),
  ]

  depends_on = [helm_release.victoria_metrics, helm_release.alertmanager]
}
