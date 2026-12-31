# The platform of the cluster lab-a, after ../addons: two ingresses, certificates, OpenBao with the passwords of all of it, Argo CD,
# metrics, logs, Grafana with its database. One file per service, helm-<service>.tf, with its values next to it; who may talk to whom is in
# helm-values-namespaces.yaml. It stands alone: without it delete this directory and `ingress_proxy` in ../cluster/terraform.tfvars.

terraform {
  # Write-only attributes and ephemeral variables: the unseal key of OpenBao.
  required_version = ">= 1.11"

  required_providers {
    external = {
      source  = "hashicorp/external"
      version = ">= 2.3"
    }
    helm = {
      source  = "hashicorp/helm"
      version = ">= 3.3"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = ">= 3.0"
    }
  }

  # As in ../cluster, under another key. This state holds the way into the cluster, and none of the
  # platform's passwords.
}

locals {
  handoff = jsondecode(file("${var.credentials_dir}/handoff.json"))

  # A database on a new volume and the images of a first installation take longer than Helm's five minutes.
  timeout = 900

  # The addresses people use. The port is part of them: Grafana and Argo CD send the browser to exactly this.
  argocd_host  = "argocd.${var.domain}"
  grafana_host = "grafana.${var.domain}"
  argocd_url   = "https://${local.argocd_host}:${var.port}"
  grafana_url  = "https://${local.grafana_host}:${var.port}"
}

provider "kubernetes" {
  config_path = "${var.credentials_dir}/mgmt.kubeconfig"
}

module "access" {
  # In a repository of its own:
  #   source = "git::https://github.com/kogeler/k8s-lab.git//terraform/modules/workload_addons/modules/access?ref=v3.2.0"
  source = "../../../../../../terraform/modules/workload_addons/modules/access"

  cluster_name = var.name
  namespace    = local.handoff.cluster_namespace
  api_host     = local.handoff.lxd_host_address
}

provider "helm" {
  kubernetes = module.access.kubernetes
}

# The cluster itself; the provider without an alias is mgmt-1, where the connection is read.
provider "kubernetes" {
  alias                  = "workload"
  host                   = module.access.kubernetes.host
  tls_server_name        = module.access.kubernetes.tls_server_name
  cluster_ca_certificate = module.access.kubernetes.cluster_ca_certificate
  client_certificate     = module.access.kubernetes.client_certificate
  client_key             = module.access.kubernetes.client_key
}
