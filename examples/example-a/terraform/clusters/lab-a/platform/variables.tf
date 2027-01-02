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

variable "openbao_unseal_key" {
  description = "The one secret of the platform, from the environment: 32 random bytes in base64 (`openssl rand -base64 32`)."
  type        = string
  sensitive   = true
  ephemeral   = true

  validation {
    condition     = can(regex("^[A-Za-z0-9+/]{43}=$", var.openbao_unseal_key))
    error_message = "32 bytes in base64: openssl rand -base64 32."
  }
}

variable "openbao_unseal_key_revision" {
  description = "Counts the unseal keys. The key is written into the cluster only when this grows (doc/runbooks/openbao.md of k8s-lab)."
  type        = number
  default     = 1
}

variable "openbao_unseal_key_change" {
  description = "True while OpenBao goes from the key of the revision before to this one: it knows both."
  type        = bool
  default     = false
}

variable "openbao_unseal_key_previous" {
  description = "The key before, from the environment, while `openbao_unseal_key_change` is true."
  type        = string
  sensitive   = true
  ephemeral   = true
  default     = null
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
    openbao     = optional(string, "2Gi")
    # Each Alertmanager: its silences and what it has sent.
    alerts = optional(string, "1Gi")
  })
  default  = {}
  nullable = false
}

variable "alerting_replicas" {
  description = "How many vmalert and how many Alertmanager there are. With one, nothing tells when it is away (ALERTING.md, Replicas)."
  type        = number
  default     = 1

  validation {
    condition     = var.alerting_replicas >= 1 && floor(var.alerting_replicas) == var.alerting_replicas
    error_message = "A whole number, 1 or more."
  }
}

variable "alerts_disabled" {
  description = "Names of rules in alerts/platform/ that are left out, both levels of a rule that has two. A rule of your own goes to alerts/custom/."
  type        = list(string)
  default     = []
  nullable    = false
}

variable "credentials_dir" {
  description = "Where the playbook left mgmt.kubeconfig and handoff.json."
  type        = string
  default     = "../../../../credentials"
}
