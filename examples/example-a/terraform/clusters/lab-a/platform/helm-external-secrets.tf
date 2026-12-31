# Brings what OpenBao holds into the Secrets of the applications: one release of charts/app-secrets for each of their namespaces.
resource "helm_release" "external_secrets" {
  name       = "external-secrets"
  namespace  = "external-secrets"
  repository = "https://charts.external-secrets.io"
  chart      = "external-secrets"
  version    = "3.0.0"
  timeout    = local.timeout
  values     = [file("${path.module}/helm-values-external-secrets.yaml")]

  depends_on = [helm_release.namespaces]
}
