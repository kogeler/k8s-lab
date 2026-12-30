# The state of Kubernetes' objects, and the state of the nodes.
resource "helm_release" "kube_state_metrics" {
  name       = "kube-state-metrics"
  namespace  = "exporters"
  repository = "https://prometheus-community.github.io/helm-charts"
  chart      = "kube-state-metrics"
  version    = "9.2.0"
  timeout    = local.timeout
  values     = [file("${path.module}/helm-values-kube-state-metrics.yaml")]

  depends_on = [helm_release.namespaces]
}

resource "helm_release" "node_exporter" {
  name       = "node-exporter"
  namespace  = "exporters"
  repository = "https://prometheus-community.github.io/helm-charts"
  chart      = "prometheus-node-exporter"
  version    = "6.0.1"
  timeout    = local.timeout
  values     = [file("${path.module}/helm-values-node-exporter.yaml")]

  depends_on = [helm_release.namespaces]
}
