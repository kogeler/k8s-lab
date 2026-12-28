# What runs in the cluster lab-a: Calico, MetalLB, Rook with Ceph, and the checks that end
# each apply. After ../cluster: the connection to the cluster is read from mgmt-1.

terraform {
  required_version = ">= 1.9"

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

  # As in ../cluster, under another key. This state holds the cluster's admin kubeconfig.
}

variable "name" {
  description = "The cluster's name, as in ../cluster."
  type        = string
}

variable "metallb" {
  description = "The addresses of its LoadBalancer Services: input `metallb` of the module."
  type        = any
}

variable "ceph" {
  description = "Input `ceph` of the module."
  type        = any
}

variable "credentials_dir" {
  description = "Where the playbook left mgmt.kubeconfig and handoff.json."
  type        = string
  default     = "../../../../credentials"
}

locals {
  handoff = jsondecode(file("${var.credentials_dir}/handoff.json"))
}

provider "kubernetes" {
  config_path = "${var.credentials_dir}/mgmt.kubeconfig"
}

module "access" {
  # In a repository of its own:
  #   source = "git::https://github.com/kogeler/k8s-lab.git//terraform/modules/workload_addons/modules/access?ref=v3.1.0"
  source = "../../../../../../terraform/modules/workload_addons/modules/access"

  cluster_name = var.name
  namespace    = local.handoff.cluster_namespace
  api_host     = local.handoff.lxd_host_address
}

provider "helm" {
  kubernetes = module.access.kubernetes
}

module "workload_addons" {
  # In a repository of its own:
  #   source = "git::https://github.com/kogeler/k8s-lab.git//terraform/modules/workload_addons?ref=v3.1.0"
  source = "../../../../../../terraform/modules/workload_addons"

  cluster              = module.access.cluster
  kubeconfig           = module.access.kubeconfig
  mgmt_kubeconfig_path = "${var.credentials_dir}/mgmt.kubeconfig"
  # pod_routing is left at its default, `direct`: Pods of different nodes talk over routes, without a tunnel.
  metallb = var.metallb
  ceph    = var.ceph
}

output "kubeconfig" {
  description = "The cluster's admin kubeconfig; `make addons` writes it to credentials/."
  value       = module.access.kubeconfig
  sensitive   = true
}
