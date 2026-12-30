# The operator of PostgreSQL. A database is an object of its own next to the service that uses it (helm-grafana.tf).
resource "helm_release" "cloudnative_pg" {
  name       = "cnpg"
  namespace  = "cnpg-system"
  repository = "https://cloudnative-pg.github.io/charts"
  chart      = "cloudnative-pg"
  version    = "0.30.0"
  timeout    = local.timeout
  values     = [file("${path.module}/helm-values-cloudnative-pg.yaml")]

  depends_on = [helm_release.namespaces]
}
