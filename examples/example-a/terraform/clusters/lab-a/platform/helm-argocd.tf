# Argo CD deploys applications. The platform itself is OpenTofu's.

resource "helm_release" "argocd_secrets" {
  name      = "argocd-secrets"
  namespace = "argocd"
  chart     = "${path.module}/charts/app-secrets"

  values = [yamlencode({ secrets = {
    argocd-secret = {
      from = ["admin-password", "server-secretkey"]
      # Argo CD keeps the tokens of its accounts in it.
      shared = true
      labels = { "app.kubernetes.io/part-of" = "argocd", "app.kubernetes.io/name" = "argocd-secret" }
      data = {
        "admin.password" = "{{ .admin_password | bcrypt }}"
        # The hash is another one each time this is rendered. Sessions end when the password has changed, not when it was.
        "admin.passwordMtime" = "{{ .admin_password_created }}"
        "server.secretkey"    = "{{ .server_secretkey }}"
      }
    }
    argocd-redis = {
      from = ["redis-password"]
      data = { auth = "{{ .redis_password }}" }
    }
  } })]

  depends_on = [helm_release.external_secrets, helm_release.openbao_config]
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
  ]

  depends_on = [helm_release.argocd_secrets, helm_release.traefik_internal]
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
