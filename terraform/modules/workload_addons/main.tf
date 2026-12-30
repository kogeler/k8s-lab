# The workload side of a workload cluster, through the root's `helm` provider (the
# workload cluster; modules/access builds its connection): the CNI the cluster
# was created for, MetalLB, Ceph when asked for, cluster-doctor. An upstream release whose CRDs its
# configuration needs is followed by a configuration release. Each part has a
# `helm test` gate. Between the CNI and its gate, the Cluster chart's own test
# waits on the management cluster until Cluster API has converged. Gates re-run
# when their releases change (revision) and when the Cluster or its ClusterClass
# changes (generation).

locals {
  charts = "${path.module}/../../../charts"
  chart_version = { for c in ["cni-calico", "cni-calico-config", "cni-cilium", "cni-gate", "metallb", "metallb-config", "rook-operator", "rook-cluster", "cluster-doctor"] :
  c => yamldecode(file("${local.charts}/${c}/Chart.yaml")).version }
  cilium = var.cluster.cni == "cilium"
  direct = var.pod_routing == "direct"

  # Puts the workload kubeconfig into a private temporary file for the command.
  with_kubeconfig = <<-EOT
    set -euo pipefail
    KUBECONFIG=$(mktemp -t k8s-lab-kubeconfig.XXXXXX)
    export KUBECONFIG
    trap 'rm -f "$KUBECONFIG"' EXIT
    printf '%s' "$WORKLOAD_KUBECONFIG" >"$KUBECONFIG"
  EOT
  gate            = "${local.with_kubeconfig}helm test \"$RELEASE\" --namespace \"$NAMESPACE\" --timeout \"$TIMEOUT\" --logs"
  # Terraform hides a command's output when its configuration holds a sensitive
  # value; the environment is neither printed nor stored.
  environment = { WORKLOAD_KUBECONFIG = nonsensitive(var.kubeconfig), TIMEOUT = var.helm_test_timeout }
}

resource "helm_release" "cni_calico" {
  count = local.cilium ? 0 : 1

  name              = "cni-calico"
  chart             = "${local.charts}/cni-calico"
  version           = local.chart_version["cni-calico"]
  namespace         = "tigera-operator"
  create_namespace  = true
  dependency_update = true
  atomic            = true
  timeout           = 1800
}

# The operator has no readiness probe: it is Available before it has created
# the CRDs the configuration release needs.
resource "terraform_data" "calico_crds" {
  count = local.cilium ? 0 : 1

  triggers_replace = helm_release.cni_calico[0].metadata.revision

  provisioner "local-exec" {
    interpreter = ["bash", "-c"]
    environment = local.environment
    # `wait --for=create` waits only when given a single object.
    command = <<-EOT
      ${local.with_kubeconfig}
      for crd in installations.operator.tigera.io apiservers.operator.tigera.io; do
        kubectl wait --for=create --timeout=300s "crd/$crd"
        # Not once: a CRD of this moment has no conditions yet, and `wait` takes that for an error.
        timeout 300 bash -c 'until kubectl wait --for=condition=Established --timeout=60s "$0"; do sleep 1; done' "crd/$crd"
      done
    EOT
  }
}

resource "helm_release" "cni_calico_config" {
  count = local.cilium ? 0 : 1

  name      = "cni-calico-config"
  chart     = "${local.charts}/cni-calico-config"
  version   = local.chart_version["cni-calico-config"]
  namespace = helm_release.cni_calico[0].namespace
  atomic    = true
  timeout   = 1800
  values    = [yamlencode({ calico = { pods = { cidrBlocks = var.cluster.pod_cidrs }, routing = var.pod_routing } })]

  depends_on = [terraform_data.calico_crds]
}

# One release: the chart brings its CRDs, and nothing of ours configures it.
resource "helm_release" "cni_cilium" {
  count = local.cilium ? 1 : 0

  name              = "cni-cilium"
  chart             = "${local.charts}/cni-cilium"
  version           = local.chart_version["cni-cilium"]
  namespace         = "kube-system"
  dependency_update = true
  atomic            = true
  timeout           = 1800
  values = [yamlencode({ cilium = {
    k8sServiceHost        = var.cluster.control_plane_endpoint.host
    k8sServicePort        = var.cluster.control_plane_endpoint.port
    routingMode           = local.direct ? "native" : "tunnel"
    autoDirectNodeRoutes  = local.direct
    ipv4NativeRoutingCIDR = local.direct ? var.cluster.pod_cidrs[0] : ""
    ipv6NativeRoutingCIDR = local.direct ? var.cluster.pod_cidrs[1] : ""
    tunnelProtocol        = local.direct ? "" : "vxlan"
  } })]
}

locals {
  # The release whose `helm test` waits until the CNI's version runs everywhere,
  # and the revisions of all of the CNI's releases.
  cni           = one(concat(helm_release.cni_calico_config, helm_release.cni_cilium))
  cni_revisions = [for r in concat(helm_release.cni_calico, helm_release.cni_calico_config, helm_release.cni_cilium) : r.metadata.revision]
}

# Cluster API has converged on the Cluster's last change: no gate may run while
# machines roll or scale. Needs the CNI: nodes are not Ready before.
resource "terraform_data" "cluster_converged" {
  triggers_replace = var.cluster.generation

  provisioner "local-exec" {
    interpreter = ["bash", "-c"]
    environment = {
      RELEASE         = var.cluster.name
      NAMESPACE       = var.cluster.namespace
      MGMT_KUBECONFIG = var.mgmt_kubeconfig_path
      # As long as the upgrade gate waits: machines that share slow disks take their time.
      TIMEOUT = "45m"
    }
    command = "helm test \"$RELEASE\" --namespace \"$NAMESPACE\" --kubeconfig \"$MGMT_KUBECONFIG\" --timeout \"$TIMEOUT\" --logs"
  }

  depends_on = [helm_release.cni_calico_config, helm_release.cni_cilium]
}

# The CNI runs everywhere at its version.
resource "terraform_data" "cni_version" {
  triggers_replace = [local.cni_revisions, var.cluster.generation]

  provisioner "local-exec" {
    interpreter = ["bash", "-c"]
    environment = merge(local.environment, { RELEASE = local.cni.name, NAMESPACE = local.cni.namespace })
    command     = local.gate
  }

  depends_on = [terraform_data.cluster_converged]
}

# Gate B's release holds nothing but its test.
resource "helm_release" "cni_gate" {
  name             = "cni-gate"
  chart            = "${local.charts}/cni-gate"
  version          = local.chart_version["cni-gate"]
  namespace        = "cni-gate"
  create_namespace = true
  atomic           = true

  depends_on = [terraform_data.cluster_converged]
}

# Gate B.
resource "terraform_data" "gate_cni" {
  triggers_replace = [local.cni_revisions, helm_release.cni_gate.metadata.revision, var.cluster.generation]

  provisioner "local-exec" {
    interpreter = ["bash", "-c"]
    environment = merge(local.environment, { RELEASE = helm_release.cni_gate.name, NAMESPACE = helm_release.cni_gate.namespace })
    command     = local.gate
  }

  depends_on = [terraform_data.cni_version]
}

# The controller and the speakers need pod networking.
resource "helm_release" "metallb" {
  name              = "metallb"
  chart             = "${local.charts}/metallb"
  version           = local.chart_version["metallb"]
  namespace         = "metallb-system"
  create_namespace  = true
  dependency_update = true
  atomic            = true
  timeout           = 1800

  depends_on = [terraform_data.gate_cni]
}

# The controller is Ready, and its CA is in the webhook configuration, before
# the webhook serves: the serving certificate reaches the Pod through a mounted
# Secret the kubelet refreshes later. Only an admission call proves it serves:
# a server-side dry run calls the webhook and stores nothing. Any answer from
# the webhook, a rejection included, is enough.
resource "terraform_data" "metallb_webhook" {
  triggers_replace = helm_release.metallb.metadata.revision

  provisioner "local-exec" {
    interpreter = ["bash", "-c"]
    environment = local.environment
    command     = <<-EOT
      ${local.with_kubeconfig}
      probe='{"apiVersion":"metallb.io/v1beta1","kind":"IPAddressPool","metadata":{"name":"k8s-lab-webhook-probe","namespace":"${helm_release.metallb.namespace}"},"spec":{"addresses":["2001:db8:ffff:ffff::/128"],"autoAssign":false}}'
      for _ in $(seq 60); do
        if out=$(printf '%s' "$probe" | kubectl create --dry-run=server -f - 2>&1) || [[ $out == *"denied the request"* ]]; then
          exit 0
        fi
        sleep 5
      done
      echo "the MetalLB webhook did not answer within 300 s: $out" >&2
      exit 1
    EOT
  }
}

# Its CRs need the CRDs of the metallb release, and Helm validates a release's
# objects before it applies any: two releases.
resource "helm_release" "metallb_config" {
  name      = "metallb-config"
  chart     = "${local.charts}/metallb-config"
  version   = local.chart_version["metallb-config"]
  namespace = helm_release.metallb.namespace
  atomic    = true
  timeout   = 1800
  values    = [yamlencode(var.metallb)]

  depends_on = [terraform_data.metallb_webhook]
}

# Gate A.
resource "terraform_data" "gate_metallb" {
  triggers_replace = [helm_release.metallb.metadata.revision, helm_release.metallb_config.metadata.revision, var.cluster.generation]

  provisioner "local-exec" {
    interpreter = ["bash", "-c"]
    environment = merge(local.environment, { RELEASE = helm_release.metallb_config.name, NAMESPACE = helm_release.metallb_config.namespace })
    command     = local.gate
  }
}

# Ceph: the operator with its CRDs, then the cluster on the disks of the worker
# groups that have one.
resource "helm_release" "rook_operator" {
  count = var.ceph.enabled ? 1 : 0

  name              = "rook-operator"
  chart             = "${local.charts}/rook-operator"
  version           = local.chart_version["rook-operator"]
  namespace         = "rook-ceph"
  create_namespace  = true
  dependency_update = true
  # No `wait`: the uninstall would wait for its CRDs, whose objects only the
  # operator that is being removed could release. Gate C shows that it runs.
  wait    = false
  timeout = 1800

  depends_on = [terraform_data.gate_metallb]
}

# Helm is done when it has sent the CRDs; the API serves them a moment later, on slow disks many seconds.
resource "terraform_data" "rook_crds" {
  count = var.ceph.enabled ? 1 : 0

  triggers_replace = helm_release.rook_operator[0].metadata.revision

  provisioner "local-exec" {
    interpreter = ["bash", "-c"]
    environment = local.environment
    command     = <<-EOT
      ${local.with_kubeconfig}
      # Not once, as for Calico's.
      established() {
        kubectl get crd --output name | grep -E '\.(ceph\.rook|csi\.ceph)\.io$' |
          xargs kubectl wait --for=condition=Established --timeout=60s
      }
      export -f established
      timeout 300 bash -c 'until established; do sleep 1; done'
    EOT
  }
}

# No `atomic`: a rollback is no way out of a failed change of a storage cluster.
# No `wait`: the operator builds the cluster after the release, Gate C waits for
# it; and a destroy does not wait for volumes that are still there.
resource "helm_release" "rook_cluster" {
  count = var.ceph.enabled ? 1 : 0

  name              = "rook-cluster"
  chart             = "${local.charts}/rook-cluster"
  version           = local.chart_version["rook-cluster"]
  namespace         = helm_release.rook_operator[0].namespace
  dependency_update = true
  wait              = false
  # Its hook waits until Ceph's monitors answer.
  timeout = 3000
  values  = [yamlencode(var.ceph.values)]

  depends_on = [terraform_data.rook_crds]
}

# Gate C.
resource "terraform_data" "gate_ceph" {
  count = var.ceph.enabled ? 1 : 0

  triggers_replace = [helm_release.rook_operator[0].metadata.revision, helm_release.rook_cluster[0].metadata.revision, var.cluster.generation]

  provisioner "local-exec" {
    interpreter = ["bash", "-c"]
    environment = merge(local.environment, { RELEASE = helm_release.rook_cluster[0].name, NAMESPACE = helm_release.rook_cluster[0].namespace, TIMEOUT = var.ceph.timeout })
    command     = local.gate
  }
}

# The health check the upgrade gate runs before and after a change of the
# cluster (tools/cluster_upgrade.py).
resource "helm_release" "cluster_doctor" {
  name             = "cluster-doctor"
  chart            = "${local.charts}/cluster-doctor"
  version          = local.chart_version["cluster-doctor"]
  namespace        = "cluster-doctor"
  create_namespace = true
  atomic           = true

  depends_on = [terraform_data.gate_metallb, terraform_data.gate_ceph]
}

# After every change of an add-on or of the cluster: the platform is healthy. The
# timeout is longer than the chart's own deadline.
resource "terraform_data" "healthy" {
  triggers_replace = [terraform_data.gate_cni.id, terraform_data.gate_metallb.id, one(terraform_data.gate_ceph[*].id), helm_release.cluster_doctor.metadata.revision]

  provisioner "local-exec" {
    interpreter = ["bash", "-c"]
    environment = merge(local.environment, { RELEASE = helm_release.cluster_doctor.name, NAMESPACE = helm_release.cluster_doctor.namespace, TIMEOUT = "25m" })
    command     = "${local.gate} --filter name=cluster-doctor-check"
  }
}
