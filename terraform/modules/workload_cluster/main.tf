# The management side of a workload cluster: its ClusterClass and its Cluster,
# two Helm releases on the management cluster (the root's `helm` provider),
# between the two halves of the upgrade gate (tools/cluster_upgrade.py). The
# Cluster release's hook publishes the API server on the LXD host and returns
# once it answers. Add-ons and their acceptance belong to workload_addons,
# applied from a second root.

locals {
  charts        = "${path.module}/../../../charts"
  chart_version = { for c in ["capi-cluster-class", "capi-workload-cluster"] : c => yamldecode(file("${local.charts}/${c}/Chart.yaml")).version }
  host_disks    = length([for g in var.cluster.worker_groups : g if g.host_disk != null])

  # The most its instances' root disks take: every node, one more of each group and
  # of the control plane while they roll (a group with a host disk lets the old one go
  # first), and the load balancer (5 GiB: profile capi-base of role lxd).
  disk_gib = (var.cluster.control_plane.count + 1) * var.cluster.control_plane.disk_gib + 5 + sum(concat([0], [
    for g in var.cluster.worker_groups : (g.count + (g.host_disk == null ? 1 : 0)) * g.disk_gib
  ]))

  # Helm merges the list in order, so the values the module owns win.
  class_values = [
    yamlencode(var.cluster_class_values),
    yamlencode({
      cluster        = { name = var.cluster.name }
      capn           = { infrastructureSecretName = var.management.infrastructure_secret_name }
      nodeType       = var.cluster.node_type
      storagePool    = var.management.storage_pool_name
      rootDiskMedia  = var.management.node_disks_media
      slowDiskTuning = var.management.slow_disk_tuning
      network        = var.cluster.network
      kubeProxy      = { enabled = var.cluster.cni != "cilium" }
      controlPlane = {
        flavor  = "c${var.cluster.control_plane.cpu}-m${var.cluster.control_plane.memory_gib}"
        diskGiB = var.cluster.control_plane.disk_gib
      }
      workerGroups = [for name, g in var.cluster.worker_groups : merge(
        { name = name, flavor = "c${g.cpu}-m${g.memory_gib}", diskGiB = g.disk_gib },
        g.host_disk == null ? {} : { hostDisk = g.host_disk, hostDiskMedia = g.host_disk_media },
      )]
    }),
  ]

  # CAPN's image server has the image unless the overrides name another one.
  custom_image = anytrue([for part in ["controlPlane", "worker"] :
  try(var.cluster_class_values[part].image.ref, "capi:kubeadm/VERSION") != "capi:kubeadm/VERSION"])

  # Everything whose change replaces machines or could break the cluster.
  change = sha256(jsonencode([
    local.chart_version, local.class_values, var.cluster.kubernetes_version, var.cluster.node_type, var.cluster.cni,
    var.cluster.pod_cidrs, var.cluster.service_cidrs, keys(var.cluster.worker_groups),
  ]))

  tool = "${path.module}/../../../tools/cluster_upgrade.py"
  gate_arguments = concat([
    "--cluster=${var.cluster.name}",
    "--namespace=${var.management.cluster_namespace}",
    "--mgmt-kubeconfig=${var.management.mgmt_kubeconfig_path}",
    "--api-host=${var.management.lxd_host_address}",
    "--target-version=${var.cluster.kubernetes_version}",
    "--node-type=${var.cluster.node_type}",
    "--cni=${var.cluster.cni}",
    "--network=${var.cluster.network}",
    "--pod-cidrs=${join(",", var.cluster.pod_cidrs)}",
    "--service-cidrs=${join(",", var.cluster.service_cidrs)}",
    "--worker-groups=${join(",", keys(var.cluster.worker_groups))}",
    "--disk-gib=${local.disk_gib}",
    "--node-disks-gib=${var.management.node_disks_gib}",
    "--backup-dir=${var.backup_dir}",
    "--converge-timeout=${coalesce(var.upgrade_timeout, local.host_disks > 0 ? "120m" : "45m")}",
  ], local.custom_image ? ["--custom-image"] : [])
  gate = "python3 \"$TOOL\" \"$STAGE\" ${join(" ", [for a in local.gate_arguments : "'${replace(a, "'", "'\\''")}'"])}"
}

# Terraform remembers a gate that passed, also when the apply broke off before a
# release changed. The Cluster carries `change` and the number of the attempt that
# brought it there; until it does, every plan gets a new number and the gate runs again.
data "external" "attempt" {
  program = concat(["python3", local.tool, "attempt", "--change=${local.change}"], local.gate_arguments)
}

# The gate before: a new version or new templates start only on a healthy
# cluster, after an etcd snapshot. When it fails, neither release has changed.
# It returns at once while the cluster does not exist.
resource "terraform_data" "upgrade_preflight" {
  triggers_replace = {
    change  = local.change
    attempt = data.external.attempt.result.attempt
  }

  provisioner "local-exec" {
    interpreter = ["bash", "-c"]
    environment = { TOOL = local.tool, STAGE = "before" }
    command     = local.gate
  }
}

resource "helm_release" "capi_cluster_class" {
  name      = "${var.cluster.name}-class"
  chart     = "${local.charts}/capi-cluster-class"
  version   = local.chart_version["capi-cluster-class"]
  namespace = var.management.cluster_namespace
  atomic    = true
  values    = local.class_values

  depends_on = [terraform_data.upgrade_preflight]
}

# No `atomic`: rolling back a failed topology change would ask Cluster API for a
# Kubernetes downgrade.
resource "helm_release" "capi_workload_cluster" {
  name      = var.cluster.name
  chart     = "${local.charts}/capi-workload-cluster"
  version   = local.chart_version["capi-workload-cluster"]
  namespace = var.management.cluster_namespace
  # A first install waits for the hook: machines, kubeconfig, published API.
  # Longer than the hook's own deadlines (45 min), so its message is the error.
  timeout = 3000

  # classRevision: a template change changes no field of the Cluster; the class
  # release's revision on the Cluster lets the add-on root see it.
  values = [yamlencode({
    cluster = {
      name           = var.cluster.name
      classRevision  = helm_release.capi_cluster_class.metadata.revision
      gate           = "${local.change}.${data.external.attempt.result.attempt}"
      nodeType       = var.cluster.node_type
      cni            = var.cluster.cni
      network        = var.cluster.network
      hostDiskGroups = local.host_disks
      diskGiB        = local.disk_gib
    }
    kubernetes = { version = var.cluster.kubernetes_version }
    topology = {
      controlPlane = { replicas = var.cluster.control_plane.count }
      workerGroups = [for name, g in var.cluster.worker_groups : { name = name, replicas = g.count }]
    }
    clusterNetwork = {
      pods     = { cidrBlocks = var.cluster.pod_cidrs }
      services = { cidrBlocks = var.cluster.service_cidrs }
    }
    apiProxy = merge(var.api_proxy, { infrastructureSecretName = var.management.infrastructure_secret_name })
    ingressProxy = merge({ ports = {} }, var.ingress_proxy == null ? null : {
      listenAddress = var.ingress_proxy.listen_address
      targetAddress = var.ingress_proxy.target_address
      proxyProtocol = var.ingress_proxy.proxy_protocol
      ports         = var.ingress_proxy.ports
    })
  })]
}

# The gate after: the rollout has finished, every node runs the version, what
# was healthy before is healthy. A failure stays: the next apply checks again.
resource "terraform_data" "upgrade_gate" {
  triggers_replace = {
    preflight = terraform_data.upgrade_preflight.id
    class     = helm_release.capi_cluster_class.metadata.revision
  }

  provisioner "local-exec" {
    interpreter = ["bash", "-c"]
    environment = { TOOL = local.tool, STAGE = "after" }
    command     = local.gate
  }

  depends_on = [helm_release.capi_workload_cluster]
}

# A change of counts replaces nothing: it only has to finish.
resource "terraform_data" "scaled" {
  triggers_replace = {
    control_plane = var.cluster.control_plane.count
    workers       = { for name, g in var.cluster.worker_groups : name => g.count }
  }

  provisioner "local-exec" {
    interpreter = ["bash", "-c"]
    environment = { TOOL = local.tool, STAGE = "converged" }
    command     = local.gate
  }

  depends_on = [terraform_data.upgrade_gate]
}
