variable "cluster" {
  description = "The workload Cluster as modules/access reads it: `name`, `namespace` (on the management cluster), `pod_cidrs` ([IPv4, IPv6]), `control_plane_endpoint` (`host`, `port`), `cni` (`calico` or `cilium`), `node_type`, `control_plane_count`, `host_disk_groups`, and `generation`, whose every change re-runs the convergence check and the gates."
  type = object({
    name                   = string
    namespace              = string
    pod_cidrs              = list(string)
    control_plane_endpoint = object({ host = string, port = number })
    cni                    = string
    node_type              = string
    control_plane_count    = number
    host_disk_groups       = number
    generation             = any
  })
}

variable "kubeconfig" {
  description = "Admin kubeconfig of the workload cluster for the commands of the gates (modules/access)."
  type        = string
  sensitive   = true
}

variable "mgmt_kubeconfig_path" {
  description = "Kubeconfig of the management cluster, where the convergence check runs (the handoff's `mgmt_kubeconfig_path`)."
  type        = string
}

variable "pod_routing" {
  description = "How Pods of different nodes reach each other, with either CNI: `direct` (routes over the internal network, no encapsulation) or `tunnel` (VXLAN). A change on a live cluster interrupts Pod traffic between nodes until the CNI runs everywhere with it."
  type        = string
  default     = "direct"

  validation {
    condition     = contains(["direct", "tunnel"], var.pod_routing)
    error_message = "pod_routing is direct or tunnel."
  }
}

variable "metallb" {
  description = "Values of charts/metallb-config: `pool.rangeV6` (required) is the cluster's VIP range on the external network."
  type        = any

  # The pattern of the chart's schema, which Helm checks only when it installs
  # the release, after Calico, the convergence check, Gate B and MetalLB.
  validation {
    condition     = can(regex("^[0-9a-fA-F:]*:[0-9a-fA-F:]*-[0-9a-fA-F:]*:[0-9a-fA-F:]*$", var.metallb.pool.rangeV6))
    error_message = "metallb.pool.rangeV6 is required: an IPv6 range <first>-<last>, e.g. 2001:db8:42:100::300-2001:db8:42:100::3ff."
  }
}

variable "ceph" {
  description = "Ceph through Rook: block volumes (StorageClass `ceph-block`, the default) and S3 buckets (`ceph-bucket`) on the host disks of the cluster's worker groups. `values` are overrides of charts/rook-cluster; `timeout` is the deadline of Gate C, which waits until Ceph is healthy. Deleting the cluster deletes the data."
  type = object({
    enabled = optional(bool, false)
    values  = optional(any, {})
    timeout = optional(string, "60m")
  })
  default = {}

  validation {
    condition     = !var.ceph.enabled || (var.cluster.node_type == "virtual-machine" && var.cluster.control_plane_count >= 3 && var.cluster.host_disk_groups >= 3)
    error_message = "Ceph needs a cluster of virtual machines with at least 3 control-plane nodes and 3 worker groups that have a host_disk: three copies on three nodes."
  }
  validation {
    condition     = can(regex("^([0-9]+(\\.[0-9]+)?(ns|us|ms|s|m|h))+$", var.ceph.timeout))
    error_message = "ceph.timeout is a duration: numbers with a unit (h, m, s, ms), e.g. 60m."
  }
}

variable "helm_test_timeout" {
  description = "Deadline of each gate (`helm test`); the wait for the machines before them has 45 minutes."
  type        = string
  default     = "30m"

  # Helm parses it as a Go duration only when the first check runs.
  validation {
    condition     = can(regex("^([0-9]+(\\.[0-9]+)?(ns|us|ms|s|m|h))+$", var.helm_test_timeout))
    error_message = "helm_test_timeout is a duration: numbers with a unit (h, m, s, ms), e.g. 15m or 1h30m."
  }
}
