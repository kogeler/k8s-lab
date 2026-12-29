resource "helm_release" "cert_manager" {
  name       = "cert-manager"
  namespace  = "cert-manager"
  repository = "oci://quay.io/jetstack/charts"
  chart      = "cert-manager"
  version    = "v1.22.0"
  timeout    = local.timeout
  values     = [file("${path.module}/helm-values-cert-manager.yaml")]

  depends_on = [helm_release.namespaces]
}

# The CA of the cluster and the ClusterIssuer `internal-ca`, for Traefik and for whatever in the cluster wants a certificate.
# cert-manager makes the key in the cluster: it is in no state and in no Helm release.
resource "helm_release" "internal_ca" {
  name      = "internal-ca"
  namespace = "cert-manager"
  chart     = "${path.module}/charts/extra-objects"

  values = [yamlencode({ objects = {
    # It signs itself.
    root = {
      apiVersion = "cert-manager.io/v1"
      kind       = "Issuer"
      metadata   = { name = "internal-ca-root" }
      spec       = { selfSigned = {} }
    }
    ca = {
      apiVersion = "cert-manager.io/v1"
      kind       = "Certificate"
      metadata   = { name = "internal-ca" }
      spec = {
        isCA       = true
        commonName = "${var.domain} CA"
        secretName = "internal-ca"
        # Clients import it by hand: it lives ten years, and a renewal keeps its key.
        duration    = "87600h"
        renewBefore = "8760h"
        privateKey  = { algorithm = "ECDSA", size = 256, rotationPolicy = "Never" }
        # Whoever steals the key can speak for these names only: clients refuse the rest.
        nameConstraints = {
          critical  = true
          permitted = { dnsDomains = [var.domain, "svc", "cluster.local"] }
          excluded  = { ipRanges = ["0.0.0.0/0", "::/0"] }
        }
        issuerRef = { kind = "Issuer", name = "internal-ca-root" }
      }
    }
    issuer = {
      apiVersion = "cert-manager.io/v1"
      kind       = "ClusterIssuer"
      metadata   = { name = "internal-ca" }
      spec       = { ca = { secretName = "internal-ca" } }
    }
  } })]

  depends_on = [helm_release.cert_manager]
}
