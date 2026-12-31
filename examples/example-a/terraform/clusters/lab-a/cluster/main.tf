# The cluster lab-a on mgmt-1: its machines, networks, versions (terraform.tfvars).
# Applied before ../addons, destroyed after it.

terraform {
  required_version = ">= 1.9"

  required_providers {
    helm = {
      source  = "hashicorp/helm"
      version = ">= 3.3"
    }
  }

  # The state is a file in this directory, encrypted (encryption.tofu). A repository several people
  # or machines use keeps it elsewhere; each root under a key of its own, e.g.
  #   backend "s3" {
  #     bucket       = "<bucket>"
  #     key          = "lab-a/cluster.tfstate"
  #     region       = "<region>"
  #     use_lockfile = true
  #   }
}

variable "cluster" {
  description = "The cluster: input `cluster` of the module."
  type        = any
}

variable "ingress_proxy" {
  description = "Ports of the host that lead into the cluster: input `ingress_proxy` of the module; null for none."
  type        = any
  default     = null
}

variable "credentials_dir" {
  description = "Where the playbook left mgmt.kubeconfig and handoff.json."
  type        = string
  default     = "../../../../credentials"
}

locals {
  # Written by the playbook.
  handoff = jsondecode(file("${var.credentials_dir}/handoff.json"))
}

provider "helm" {
  kubernetes = {
    config_path = "${var.credentials_dir}/mgmt.kubeconfig"
  }
}

module "workload_cluster" {
  # The repository this example is in. In a repository of its own, from Git at the tag of
  # vendor/k8s-lab:
  #   source = "git::https://github.com/kogeler/k8s-lab.git//terraform/modules/workload_cluster?ref=v3.3.0"
  source = "../../../../../../terraform/modules/workload_cluster"

  management = merge(local.handoff, { mgmt_kubeconfig_path = "${var.credentials_dir}/mgmt.kubeconfig" })
  backup_dir = "${var.credentials_dir}/backup"
  cluster    = var.cluster

  ingress_proxy = var.ingress_proxy
}
