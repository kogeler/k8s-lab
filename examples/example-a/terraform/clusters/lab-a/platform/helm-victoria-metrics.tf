# VictoriaMetrics: its operator, the cluster that keeps the metrics, the agent that collects them. The operator makes both from one object each,
# lets their volumes grow, and takes scrape objects from every namespace.

locals {
  # Of the cluster and of vmagent. The operator has a default of its own, which is an older one.
  victoria_metrics_version = "v1.159.0"
}

resource "helm_release" "victoria_metrics_operator" {
  name       = "victoria-metrics-operator"
  namespace  = "victoria-metrics"
  repository = "https://victoriametrics.github.io/helm-charts"
  chart      = "victoria-metrics-operator"
  version    = "0.69.0"
  timeout    = local.timeout
  values     = [file("${path.module}/helm-values-victoria-metrics-operator.yaml")]

  # cert-manager makes the certificate of its webhook.
  depends_on = [helm_release.namespaces, helm_release.cert_manager]
}

# Helm does not wait for what the operator makes of an object; `make platform` does.
resource "helm_release" "victoria_metrics" {
  name      = "victoria-metrics"
  namespace = "victoria-metrics"
  chart     = "${path.module}/charts/extra-objects"

  values = [
    file("${path.module}/helm-values-victoria-metrics.yaml"),
    yamlencode({ objects = { cluster = { spec = {
      clusterVersion  = "${local.victoria_metrics_version}-cluster"
      retentionPeriod = var.storage.metrics_retention
      vmstorage = { storage = { volumeClaimTemplate = { spec = {
        resources = { requests = { storage = var.storage.metrics } }
      } } } }
    } } } }),
  ]

  depends_on = [helm_release.victoria_metrics_operator]
}

resource "helm_release" "vmagent" {
  name      = "vmagent"
  namespace = "victoria-metrics"
  chart     = "${path.module}/charts/extra-objects"

  values = [
    file("${path.module}/helm-values-vmagent.yaml"),
    yamlencode({ objects = { agent = { spec = {
      image = { tag = local.victoria_metrics_version }
      statefulStorage = { volumeClaimTemplate = { spec = {
        resources = { requests = { storage = var.storage.metrics_buffer } }
      } } }
    } } } }),
  ]

  depends_on = [helm_release.victoria_metrics]
}
