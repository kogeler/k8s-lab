# The bucket is a release of its own. Its removal deletes the logs.
resource "helm_release" "loki_bucket" {
  name      = "loki-bucket"
  namespace = "loki"
  chart     = "${path.module}/charts/extra-objects"

  # Rook makes the bucket and puts its keys into a Secret of this name.
  values = [yamlencode({ objects = {
    bucket = {
      apiVersion = "objectbucket.io/v1alpha1"
      kind       = "ObjectBucketClaim"
      metadata   = { name = "loki-bucket" }
      spec = {
        bucketName       = "loki"
        storageClassName = "ceph-bucket"
        additionalConfig = { maxSize = var.storage.logs }
      }
    }
  } })]

  depends_on = [helm_release.namespaces]
}

resource "helm_release" "loki" {
  name       = "loki"
  namespace  = "loki"
  repository = "https://grafana-community.github.io/helm-charts"
  chart      = "loki"
  version    = "22.8.1"
  timeout    = local.timeout

  values = [
    file("${path.module}/helm-values-loki.yaml"),
    yamlencode({
      loki         = { limits_config = { retention_period = var.storage.logs_retention } }
      singleBinary = { persistence = { size = var.storage.logs_buffer } }
    }),
  ]

  depends_on = [helm_release.loki_bucket]
}
