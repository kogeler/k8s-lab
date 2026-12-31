resource "helm_release" "grafana_secrets" {
  name      = "grafana-secrets"
  namespace = "grafana"
  chart     = "${path.module}/charts/app-secrets"

  values = [yamlencode({ secrets = {
    grafana-secrets = {
      from = ["admin-password", "secret-key"]
      data = {
        admin-user     = "admin"
        admin-password = "{{ .admin_password }}"
        secret-key     = "{{ .secret_key }}"
      }
    }
    # For the database, which takes a new password at once, and for Grafana.
    grafana-db-app = {
      from   = ["db-password"]
      type   = "kubernetes.io/basic-auth"
      labels = { "cnpg.io/reload" = "" }
      data   = { username = "grafana", password = "{{ .db_password }}" }
    }
  } })]

  depends_on = [helm_release.external_secrets, helm_release.openbao_config]
}

# Grafana's PostgreSQL, a release of its own: the removal of Grafana leaves the data.
resource "helm_release" "grafana_db" {
  name      = "grafana-db"
  namespace = "grafana"
  chart     = "${path.module}/charts/extra-objects"

  values = [yamlencode({ objects = {
    # Of the cluster's own CA, which lives ten years: Grafana verifies the server by it. The operator's own CA lasts 90 days.
    certificate = {
      apiVersion = "cert-manager.io/v1"
      kind       = "Certificate"
      metadata   = { name = "grafana-db-server" }
      spec = {
        secretName     = "grafana-db-server"
        secretTemplate = { labels = { "cnpg.io/reload" = "" } }
        usages         = ["server auth"]
        dnsNames       = [for s in ["rw", "r", "ro"] : "grafana-db-${s}.grafana.svc"]
        privateKey     = { algorithm = "ECDSA", size = 256 }
        issuerRef      = { kind = "ClusterIssuer", name = "internal-ca" }
      }
    }
    database = {
      apiVersion = "postgresql.cnpg.io/v1"
      kind       = "Cluster"
      metadata   = { name = "grafana-db" }
      spec = {
        # From the catalog of CloudNativePG (github.com/cloudnative-pg/artifacts, image-catalogs, minimal-trixie).
        imageName = "ghcr.io/cloudnative-pg/postgresql:19.0-202612280809-minimal-trixie@sha256:6d49d27c46357c97e4e6b3226c5a7128abf20f342ee8efb5571ac501c64ba800"
        # One: Ceph has three copies of its volume, and a lost node costs a start on another one. A budget for the only
        # instance would block every drain.
        instances    = 1
        enablePDB    = false
        bootstrap    = { initdb = { database = "grafana", owner = "grafana", secret = { name = "grafana-db-app" } } }
        certificates = { serverCASecret = "grafana-db-server", serverTLSSecret = "grafana-db-server" }
        storage      = { storageClass = "ceph-block", size = var.storage.grafana_db }
        resources = {
          requests = { cpu = "50m", memory = "256Mi" }
          limits   = { memory = "512Mi" }
        }
        inheritedMetadata = { annotations = { "prometheus.io/scrape" = "true", "prometheus.io/port" = "9187" } }
      }
    }
  } })]

  depends_on = [helm_release.cloudnative_pg, helm_release.internal_ca, helm_release.grafana_secrets]
}

resource "helm_release" "grafana" {
  name       = "grafana"
  namespace  = "grafana"
  repository = "https://grafana-community.github.io/helm-charts"
  chart      = "grafana"
  version    = "15.7.1"
  timeout    = local.timeout

  values = [
    file("${path.module}/helm-values-grafana.yaml"),
    yamlencode({
      ingress       = { hosts = [local.grafana_host] }
      "grafana.ini" = { server = { domain = local.grafana_host, root_url = local.grafana_url } }
    }),
  ]

  depends_on = [
    helm_release.grafana_db,
    helm_release.loki,
    helm_release.traefik_internal,
    helm_release.victoria_metrics,
  ]
}
