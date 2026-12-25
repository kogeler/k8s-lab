# Root 1 of a test cluster: its management side (terraform/modules/workload_cluster).
# The clusters are in ../clusters/<name>/cluster.tfvars.json, the state of each in a
# Terraform workspace of its name. A deployment gives every cluster roots of its
# own instead (examples/example-a).

locals {
  # The other CNI on the same cluster (scenario workload-vm).
  cluster = merge(var.cluster, var.cni == null ? {} : { cni = var.cni })
  handoff = jsondecode(file(coalesce(var.handoff_path, "${path.module}/../../../../../.artifacts/handoff.json")))
}

provider "helm" {
  kubernetes = {
    config_path = coalesce(var.mgmt_kubeconfig_path, local.handoff.mgmt_kubeconfig_path)
  }
}

module "workload_cluster" {
  source = "../../../../../terraform/modules/workload_cluster"

  management = merge(local.handoff, {
    mgmt_kubeconfig_path = coalesce(var.mgmt_kubeconfig_path, local.handoff.mgmt_kubeconfig_path)
    cluster_namespace    = coalesce(var.namespace, local.handoff.cluster_namespace)
  })
  backup_dir           = coalesce(var.backup_dir, "${path.module}/../../../../../.artifacts/backup")
  cluster              = local.cluster
  cluster_class_values = var.cluster_class_values
  ingress_proxy        = var.ingress_proxy
  upgrade_timeout      = var.upgrade_timeout
}
