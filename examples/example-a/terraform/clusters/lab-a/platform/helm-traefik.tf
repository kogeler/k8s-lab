# Two Traefiks that know nothing of each other: `external` on a public IPv6 address, `internal` behind the port of the host.

locals {
  traefik_chart_version = "43.4.0"
}

# Helm installs the CRDs of a chart's crds/ once and never upgrades them. So they are rendered from the chart of the same version and
# applied here, once for both. With the platform they go too, and every IngressRoute and Middleware with them.
data "helm_template" "traefik_crds" {
  name         = "traefik"
  repository   = "https://traefik.github.io/charts"
  chart        = "traefik"
  version      = local.traefik_chart_version
  include_crds = true
  # Rendering asks no cluster; without a version the chart takes it for one too old.
  kube_version = "1.37.0"
}

resource "kubernetes_manifest" "traefik_crd" {
  provider = kubernetes.workload
  for_each = { for crd in data.helm_template.traefik_crds.crds : yamldecode(crd).metadata.name => yamldecode(crd) }

  manifest = each.value

  field_manager {
    name            = "opentofu"
    force_conflicts = true
  }
}

resource "helm_release" "traefik_external" {
  name       = "traefik"
  namespace  = "traefik-external"
  repository = "https://traefik.github.io/charts"
  chart      = "traefik"
  version    = local.traefik_chart_version
  timeout    = local.timeout
  skip_crds  = true

  values = [
    file("${path.module}/helm-values-traefik.yaml"),
    file("${path.module}/helm-values-traefik-external.yaml"),
  ]

  depends_on = [helm_release.namespaces, kubernetes_manifest.traefik_crd]
}

resource "helm_release" "traefik_internal" {
  name       = "traefik"
  namespace  = "traefik-internal"
  repository = "https://traefik.github.io/charts"
  chart      = "traefik"
  version    = local.traefik_chart_version
  timeout    = local.timeout
  skip_crds  = true

  values = [
    file("${path.module}/helm-values-traefik.yaml"),
    file("${path.module}/helm-values-traefik-internal.yaml"),
    yamlencode({
      ports   = { websecure = { exposedPort = var.port } }
      service = { annotations = { "metallb.io/loadBalancerIPs" = var.address } }
      # One certificate for every service of the zone; its key is in this namespace only.
      extraObjects = [{
        apiVersion = "cert-manager.io/v1"
        kind       = "Certificate"
        metadata   = { name = "wildcard" }
        spec = {
          secretName = "wildcard"
          dnsNames   = ["*.${var.domain}"]
          privateKey = { algorithm = "ECDSA", size = 256 }
          issuerRef  = { kind = "ClusterIssuer", name = "internal-ca" }
        }
      }]
    }),
  ]

  depends_on = [helm_release.namespaces, kubernetes_manifest.traefik_crd, helm_release.internal_ca]
}
