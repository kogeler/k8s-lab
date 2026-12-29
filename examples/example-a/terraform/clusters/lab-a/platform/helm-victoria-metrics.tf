resource "helm_release" "victoria_metrics" {
  name       = "victoria-metrics"
  namespace  = "victoria-metrics"
  repository = "https://victoriametrics.github.io/helm-charts"
  chart      = "victoria-metrics-cluster"
  version    = "0.58.0"
  timeout    = local.timeout

  values = [
    file("${path.module}/helm-values-victoria-metrics.yaml"),
    yamlencode({ vmstorage = {
      retentionPeriod  = var.storage.metrics_retention
      persistentVolume = { size = var.storage.metrics }
    } }),
  ]

  depends_on = [helm_release.namespaces]
}

resource "helm_release" "vmagent" {
  name       = "vmagent"
  namespace  = "victoria-metrics"
  repository = "https://victoriametrics.github.io/helm-charts"
  chart      = "victoria-metrics-agent"
  version    = "0.55.0"
  timeout    = local.timeout

  values = [
    file("${path.module}/helm-values-vmagent.yaml"),
    yamlencode({ persistentVolume = { size = var.storage.metrics_buffer } }),
  ]

  depends_on = [helm_release.victoria_metrics]
}
