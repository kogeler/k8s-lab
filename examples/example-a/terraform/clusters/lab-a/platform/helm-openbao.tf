# OpenBao makes and keeps the passwords and keys of the platform. It unseals itself with the one key given from outside; the
# applications get theirs through External Secrets (charts/app-secrets), so they run on while it is away.

resource "helm_release" "openbao_objects" {
  name      = "openbao-objects"
  namespace = "openbao"
  chart     = "${path.module}/charts/extra-objects"

  values = [yamlencode({ objects = {
    certificate = {
      apiVersion = "cert-manager.io/v1"
      kind       = "Certificate"
      metadata   = { name = "openbao" }
      spec = {
        secretName = "openbao-tls"
        usages     = ["server auth"]
        dnsNames   = ["openbao.openbao.svc", "openbao.openbao.svc.cluster.local"]
        privateKey = { algorithm = "ECDSA", size = 256 }
        issuerRef  = { kind = "ClusterIssuer", name = "internal-ca" }
      }
    }
    # The administrator of OpenBao: whoever may make tokens for this account (../../../../openbao.sh).
    admin = {
      apiVersion                   = "v1"
      kind                         = "ServiceAccount"
      metadata                     = { name = "openbao-admin" }
      automountServiceAccountToken = false
    }
  } })]

  depends_on = [helm_release.internal_ca]
}

# No Helm release, whose record in the cluster and in the state would hold the key. `data_wo` is in no state and in no plan; it is
# written when the revision changes, and only then.
resource "kubernetes_secret_v1" "openbao_unseal" {
  provider = kubernetes.workload

  metadata {
    name      = "openbao-unseal"
    namespace = "openbao"
  }
  data_wo = merge(
    { "${var.openbao_unseal_key_revision}.key" = var.openbao_unseal_key },
    var.openbao_unseal_key_change ? { "${var.openbao_unseal_key_revision - 1}.key" = var.openbao_unseal_key_previous } : {},
  )
  data_wo_revision = 2 * var.openbao_unseal_key_revision + (var.openbao_unseal_key_change ? 1 : 0)

  depends_on = [helm_release.namespaces]
}

resource "helm_release" "openbao" {
  name       = "openbao"
  namespace  = "openbao"
  repository = "https://openbao.github.io/openbao-helm"
  chart      = "openbao"
  version    = "0.30.9"
  timeout    = local.timeout

  values = [
    file("${path.module}/helm-values-openbao.yaml"),
    yamlencode({ server = {
      dataStorage = { size = var.storage.openbao }
      standalone = { config = templatefile("${path.module}/openbao.hcl.tftpl", {
        revision = var.openbao_unseal_key_revision
        change   = var.openbao_unseal_key_change
      }) }
    } }),
  ]

  depends_on = [helm_release.openbao_objects, kubernetes_secret_v1.openbao_unseal]
}

# What OpenBao generates, and who reads it. The release waits for its Job.
resource "helm_release" "openbao_config" {
  name          = "openbao-config"
  namespace     = "openbao"
  chart         = "${path.module}/charts/openbao-config"
  timeout       = local.timeout
  wait_for_jobs = true
  values        = [file("${path.module}/helm-values-openbao-config.yaml")]

  depends_on = [helm_release.openbao]
}
