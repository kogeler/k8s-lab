# Argo CD deploys applications. The platform itself is OpenTofu's.

# bcrypt() gives another hash every time: the one made for a password is kept, with the time of the change, until the password
# changes. timestamp() is known only when it is applied, so no plan shows a hash that is not the one applied.
resource "terraform_data" "argocd_admin" {
  triggers_replace = sha256(var.argocd_admin_password)
  input = {
    hash  = bcrypt(timestamp() == "" ? "" : var.argocd_admin_password)
    mtime = timestamp()
  }

  lifecycle {
    ignore_changes = [input]
  }
}

resource "helm_release" "argocd" {
  name       = "argocd"
  namespace  = "argocd"
  repository = "https://argoproj.github.io/argo-helm"
  chart      = "argo-cd"
  version    = "10.20.14"
  timeout    = local.timeout

  values = [
    file("${path.module}/helm-values-argocd.yaml"),
    yamlencode({
      global  = { domain = local.argocd_host }
      configs = { cm = { url = local.argocd_url } }
    }),
    yamlencode({ configs = { secret = {
      argocdServerAdminPassword      = terraform_data.argocd_admin.output.hash
      argocdServerAdminPasswordMtime = terraform_data.argocd_admin.output.mtime
    } } }),
  ]

  depends_on = [helm_release.namespaces, helm_release.traefik_internal]
}

resource "helm_release" "argocd_projects" {
  name      = "argocd-projects"
  namespace = "argocd"
  chart     = "${path.module}/charts/extra-objects"

  values = [yamlencode({ objects = {
    # For services of the owner of the cluster: any source, any namespace, any kind. Give applications of others a narrower one.
    infra = {
      apiVersion = "argoproj.io/v1alpha1"
      kind       = "AppProject"
      metadata   = { name = "infra" }
      spec = {
        description              = "Infrastructure services"
        sourceRepos              = ["*"]
        clusterResourceWhitelist = [{ group = "*", kind = "*" }]
        destinations             = [{ namespace = "*", server = "https://kubernetes.default.svc" }]
      }
    }
  } })]

  depends_on = [helm_release.argocd]
}
