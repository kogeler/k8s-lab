variable "management" {
  description = "The management side, as its handoff file `handoff.json` describes it. `cluster_namespace` holds the CAPN identity Secret `infrastructure_secret_name`; `mgmt_kubeconfig_path` is a path on this machine."
  type = object({
    lxd_host_address           = string
    cluster_namespace          = string
    infrastructure_secret_name = string
    mgmt_kubeconfig_path       = string
    storage_pool_name          = string
    node_disks_gib             = number
    node_disks_media           = string
    slow_disk_tuning           = bool
    vm_supported               = bool
    cluster_networks           = map(any)
  })
}

variable "cluster" {
  description = <<-EOT
    The workload cluster. `node_type` is what every node is, `container` (unprivileged LXC) or
    `virtual-machine`; `cni` is `calico` or `cilium` (virtual machines only); neither changes on a
    live cluster. `network` is the cluster's own internal network, a name of `k8s_lab_cluster_networks`
    of the management side that no other cluster uses: the clusters do not reach each other, and
    `mgmt-1` reaches this one's API server only; it is fixed for the cluster's life. A worker group is a set of machines of one size; `host_disk`, the
    name of a block device in `lxd_disk_sources` of the LXD host, goes to the group's single virtual
    machine (Ceph); `host_disk_media`, `ssd` or `hdd`, says what it is on, for a virtual machine cannot see it. `disk_gib` is a node's
    root disk; all disks of all clusters, with one more node per group while it rolls, fit into the
    host's node pool, or the plan is refused. CIDRs are [IPv4, IPv6].
  EOT
  type = object({
    name               = string
    kubernetes_version = string
    network            = string
    node_type          = optional(string, "container")
    cni                = optional(string, "calico")
    control_plane = optional(object({
      count      = optional(number, 3)
      cpu        = optional(number, 2)
      memory_gib = optional(number, 4)
      disk_gib   = optional(number, 20)
    }), {})
    worker_groups = optional(map(object({
      count           = optional(number, 1)
      cpu             = optional(number, 2)
      memory_gib      = optional(number, 4)
      disk_gib        = optional(number, 20)
      host_disk       = optional(string)
      host_disk_media = optional(string, "ssd")
    })), { default = { count = 2 } })
    pod_cidrs     = list(string)
    service_cidrs = list(string)
  })

  validation {
    condition     = can(regex("^v[0-9]+\\.[0-9]+\\.[0-9]+$", var.cluster.kubernetes_version))
    error_message = "kubernetes_version is v<major>.<minor>.<patch>, e.g. v1.37.0."
  }
  validation {
    condition     = contains(keys(var.management.cluster_networks), var.cluster.network)
    error_message = "network is one of the workload clusters' networks on this host (k8s_lab_cluster_networks): ${join(", ", keys(var.management.cluster_networks))}."
  }
  validation {
    condition     = contains(["container", "virtual-machine"], var.cluster.node_type)
    error_message = "node_type is container or virtual-machine."
  }
  validation {
    condition     = var.cluster.node_type == "container" || var.management.vm_supported
    error_message = "node_type virtual-machine: LXD on this host offers no virtual machines (vm_supported in the handoff; is /dev/kvm there?)."
  }
  validation {
    condition     = var.cluster.cni == "calico" || (var.cluster.cni == "cilium" && var.cluster.node_type == "virtual-machine")
    error_message = "cni is calico, or cilium on node_type virtual-machine: its eBPF programs need privileges an unprivileged container does not have."
  }
  validation {
    condition     = var.cluster.control_plane.count % 2 == 1 && var.cluster.control_plane.count > 0
    error_message = "control_plane.count is a positive odd number (stacked etcd)."
  }
  validation {
    condition     = alltrue([for g in var.cluster.worker_groups : g.count >= 0 && floor(g.count) == g.count])
    error_message = "A worker group's count is a whole number, 0 or more."
  }
  validation {
    condition     = sum(concat([0], [for g in var.cluster.worker_groups : g.count])) >= 2
    error_message = "worker_groups hold at least 2 machines in total: the CNI gate spreads its servers over two workers."
  }
  validation {
    condition     = alltrue([for name in keys(var.cluster.worker_groups) : can(regex("^[a-z]([-a-z0-9]{0,18}[a-z0-9])?$", name))])
    error_message = "A worker group's name has at most 20 lower-case letters, digits and dashes, starts with a letter and does not end with a dash."
  }
  validation {
    condition = alltrue([for g in var.cluster.worker_groups :
    g.host_disk == null ? true : g.count == 1 && var.cluster.node_type == "virtual-machine" && can(regex("^[a-z0-9]([-a-z0-9]*[a-z0-9])?$", g.host_disk))])
    error_message = "host_disk is a name of lxd_disk_sources (lower-case letters, digits, dashes), of a group with count = 1, on node_type virtual-machine."
  }
  validation {
    condition     = alltrue([for g in var.cluster.worker_groups : contains(["ssd", "hdd"], g.host_disk_media)])
    error_message = "host_disk_media is ssd or hdd."
  }
  validation {
    condition     = length(distinct([for g in var.cluster.worker_groups : g.host_disk if g.host_disk != null])) == length([for g in var.cluster.worker_groups : g.host_disk if g.host_disk != null])
    error_message = "Two worker groups name the same host_disk."
  }
  validation {
    condition     = alltrue([for g in concat([var.cluster.control_plane], values(var.cluster.worker_groups)) : g.disk_gib >= 10 && floor(g.disk_gib) == g.disk_gib])
    error_message = "disk_gib is a whole number, 10 or more: a node's image alone takes about 2 GiB, what runs on it comes on top."
  }
  # `try` turns a missing entry into false: `&&` does not short-circuit before
  # Terraform 1.12.
  validation {
    condition = alltrue([for c in [var.cluster.pod_cidrs, var.cluster.service_cidrs] : try(
      length(c) == 2
      && can(cidrhost(c[0], 0)) && !strcontains(c[0], ":")
      && can(cidrhost(c[1], 0)) && can(regex("^[fF][cCdD][0-9a-fA-F]{2}:", c[1])),
    false)])
    error_message = "pod_cidrs and service_cidrs are [IPv4 CIDR, IPv6 CIDR in fc00::/7], e.g. [\"10.244.0.0/16\", \"fd42:77:2::/56\"]: the nodes close the external network to those addresses."
  }
}

variable "backup_dir" {
  description = "Directory on this machine for the etcd snapshot taken before every upgrade (`<backup_dir>/<cluster>/<time>-<from>-<to>/`). It holds every Secret of the cluster; nothing in it is ever deleted."
  type        = string
}

variable "upgrade_timeout" {
  description = "How long a rollout may take before the gate gives up (the rollout itself goes on); null = 45m, with host disks 120m."
  type        = string
  default     = null

  validation {
    condition     = var.upgrade_timeout == null || can(regex("^([0-9]+(h|m|s))+$", var.upgrade_timeout))
    error_message = "upgrade_timeout is a duration in h, m and s, e.g. 45m or 1h30m."
  }
}

variable "api_proxy" {
  description = "Overrides of the API publication on the LXD host, as the values `apiProxy` of charts/capi-workload-cluster (e.g. `listenAddress`, `port`)."
  type        = any
  default     = {}
}

variable "cluster_class_values" {
  description = "Overrides of the values of charts/capi-cluster-class (images, profiles, devices, kubeadm arguments and commands of control plane, workers and load balancer). A change renames the templates it touches, and the machines roll; CAPN never replaces an existing load balancer, so load-balancer values reach only a new cluster."
  type        = any
  default     = {}
}

variable "ingress_proxy" {
  description = "Host ports that lead into the cluster, off by default: each of `ports` (name = port, any that is free on the host) of the host address `listen_address` (every IPv4 address by default; the host's firewall says who reaches it) goes through the cluster's load-balancer instance to the same port of `target_address`, an address of the cluster's internal MetalLB range (`metallb.pool.internalRangeV4` of the add-on root) that the ingress controller's Service asks for. With `proxy_protocol` the target gets the client's address in a PROXY header and must expect one."
  type = object({
    listen_address = optional(string, "0.0.0.0")
    target_address = string
    ports          = map(number)
    proxy_protocol = optional(bool, false)
  })
  default = null

  validation {
    condition     = var.ingress_proxy == null || try(alltrue([for a in [var.ingress_proxy.listen_address, var.ingress_proxy.target_address] : can(regex("^[0-9.]+$", a)) && can(cidrhost("${a}/32", 0))]), false)
    error_message = "ingress_proxy.listen_address and target_address are IPv4 addresses."
  }
  validation {
    condition     = var.ingress_proxy == null || try(alltrue([for name, port in var.ingress_proxy.ports : can(regex("^[a-z]([-a-z0-9]{0,30}[a-z0-9])?$", name)) && port >= 1 && port <= 65535]), false)
    error_message = "ingress_proxy.ports maps names (lower-case letters, digits, dashes) to ports 1-65535."
  }
  validation {
    condition     = var.ingress_proxy == null || try(length(distinct(values(var.ingress_proxy.ports))) == length(var.ingress_proxy.ports), false)
    error_message = "ingress_proxy.ports names one port twice."
  }
}
