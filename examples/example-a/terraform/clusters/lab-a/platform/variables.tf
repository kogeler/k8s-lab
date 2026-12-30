variable "name" {
  description = "The cluster's name, as in ../cluster."
  type        = string
}

variable "domain" {
  description = "The zone of the internal services: each is <name>.<domain>, one label deep. In no DNS."
  type        = string
}

variable "address" {
  description = "Address of the internal Traefik: `ingress_proxy.target_address` of ../cluster, in `internalRangeV4` of ../addons."
  type        = string
}

variable "port" {
  description = "Port of the internal services on the host: `ingress_proxy.ports` of ../cluster."
  type        = number
}

variable "argocd_admin_password" {
  description = "Password of `admin` in Argo CD. A change here changes it."
  type        = string
  sensitive   = true

  validation {
    condition     = length(var.argocd_admin_password) >= 12 && length(var.argocd_admin_password) <= 72
    error_message = "12 to 72 characters: bcrypt reads no more."
  }
}

variable "grafana_admin_password" {
  description = "Password of `admin` in Grafana, read once, when its database is made. Later it is changed in Grafana (README.md)."
  type        = string
  sensitive   = true

  validation {
    condition     = length(var.grafana_admin_password) >= 12
    error_message = "12 characters or more."
  }
}

variable "storage" {
  description = "What the platform may write to Ceph, and for how long it keeps it. Volumes only grow (README.md, Volumes)."
  type = object({
    # Each of three vmstorage; every value is on two of them.
    metrics           = optional(string, "10Gi")
    metrics_retention = optional(string, "30d")
    # What vmagent keeps while it cannot write.
    metrics_buffer = optional(string, "5Gi")
    # A quota of the bucket; a power of 1000 or 1024 (G, Gi).
    logs           = optional(string, "30G")
    logs_retention = optional(string, "30d")
    # What Loki has accepted and not yet written to the bucket.
    logs_buffer = optional(string, "10Gi")
    grafana_db  = optional(string, "10Gi")
  })
  default  = {}
  nullable = false
}

variable "credentials_dir" {
  description = "Where the playbook left mgmt.kubeconfig and handoff.json."
  type        = string
  default     = "../../../../credentials"
}
