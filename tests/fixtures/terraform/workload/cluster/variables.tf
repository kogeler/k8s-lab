# Values in ../clusters/<name>/*.tfvars.json.

variable "handoff_path" {
  description = "The management side's handoff file; null = .artifacts/handoff.json at the repository root."
  type        = string
  default     = null
}

variable "mgmt_kubeconfig_path" {
  description = "Kubeconfig of the management cluster on this machine; null = the handoff's `mgmt_kubeconfig_path`, a path on the machine that ran Ansible."
  type        = string
  default     = null
}

variable "namespace" {
  description = "Namespace of the Cluster on the management cluster, one that holds the CAPN identity Secret; null = the handoff's `cluster_namespace`."
  type        = string
  default     = null
}

variable "backup_dir" {
  description = "Directory of the etcd snapshots taken before upgrades; null = .artifacts/backup at the repository root."
  type        = string
  default     = null
}

variable "cluster" {
  type = any
}

variable "cni" {
  description = "In place of the `cni` of `cluster`; null = as there."
  type        = string
  default     = null
}

variable "cluster_class_values" {
  type    = any
  default = {}
}

variable "ingress_proxy" {
  description = "Module input `ingress_proxy`."
  type        = any
  default     = null
}

variable "upgrade_timeout" {
  description = "Module input `upgrade_timeout`."
  type        = string
  default     = null
}
