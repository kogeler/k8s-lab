# The logs of all Pods, read from the disk of their node.
resource "helm_release" "alloy_logs" {
  name       = "alloy-logs"
  namespace  = "alloy"
  repository = "https://grafana.github.io/helm-charts"
  chart      = "alloy"
  version    = "1.17.0"
  timeout    = local.timeout
  values     = [file("${path.module}/helm-values-alloy-logs.yaml")]

  depends_on = [helm_release.loki]
}

# The events of Kubernetes: one reader for the cluster, or each would arrive once per node.
resource "helm_release" "alloy_events" {
  name       = "alloy-events"
  namespace  = "alloy"
  repository = "https://grafana.github.io/helm-charts"
  chart      = "alloy"
  version    = "1.17.0"
  timeout    = local.timeout
  values     = [file("${path.module}/helm-values-alloy-events.yaml")]

  depends_on = [helm_release.loki]
}
