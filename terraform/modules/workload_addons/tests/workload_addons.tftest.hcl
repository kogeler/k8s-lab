# Plan-mode tests with a mocked Helm provider: what the module hands the charts,
# what re-runs each check, and which inputs it refuses.
#
# Terraform and OpenTofu run the same file. OpenTofu has no `override_during`: `make check` gives it a
# copy without those lines. It also wants every attribute of an overridden object, and knows no `var`
# in the variables of a run: these start from the outputs of the run `given`.

mock_provider "helm" {}

variables {
  cluster = {
    name                   = "k8s-lab-test"
    namespace              = "capi-clusters"
    pod_cidrs              = ["10.244.0.0/16", "fd42:77:2::/56"]
    control_plane_endpoint = { host = "fd42:77:1::10", port = 6443 }
    cni                    = "calico"
    node_type              = "container"
    control_plane_count    = 3
    host_disk_groups       = 0
    generation             = [1, 1]
  }
  kubeconfig           = "apiVersion: v1\nkind: Config\n"
  mgmt_kubeconfig_path = "/nonexistent/mgmt.kubeconfig"
  metallb              = { pool = { rangeV6 = "2001:db8:42:100::300-2001:db8:42:100::3ff" } }
}

# The variables above, as outputs.
run "given" {
  module {
    source = "./tests/given"
  }
}

run "hands_the_charts_their_values" {
  command = plan

  assert {
    condition = alltrue([for r in [helm_release.cni_calico[0], helm_release.cni_calico_config[0], helm_release.cni_gate, helm_release.metallb, helm_release.metallb_config, helm_release.cluster_doctor] :
    r.version == yamldecode(file("${path.module}/../../../charts/${r.name}/Chart.yaml")).version])
    error_message = "chart versions come from Chart.yaml"
  }
  assert {
    condition     = yamldecode(helm_release.cni_calico_config[0].values[0]) == { calico = { pods = { cidrBlocks = ["10.244.0.0/16", "fd42:77:2::/56"] }, routing = "direct" } }
    error_message = "Calico's pools are the Cluster's pod CIDRs"
  }
  assert {
    condition     = yamldecode(helm_release.metallb_config.values[0]) == var.metallb
    error_message = "metallb is the values of charts/metallb-config"
  }
}

run "routes_cilium_directly" {
  command = plan
  variables {
    cluster = merge(run.given.cluster, { cni = "cilium", node_type = "virtual-machine" })
  }
  assert {
    condition = yamldecode(helm_release.cni_cilium[0].values[0]).cilium == {
      k8sServiceHost        = "fd42:77:1::10", k8sServicePort = 6443, routingMode = "native", autoDirectNodeRoutes = true,
      ipv4NativeRoutingCIDR = "10.244.0.0/16", ipv6NativeRoutingCIDR = "fd42:77:2::/56", tunnelProtocol = ""
    }
    error_message = "Cilium reaches the API server at the Cluster's endpoint and routes its pod CIDRs without a tunnel"
  }
}

run "tunnels_on_request" {
  command = plan
  variables {
    pod_routing = "tunnel"
    cluster     = merge(run.given.cluster, { cni = "cilium", node_type = "virtual-machine" })
  }
  assert {
    condition     = yamldecode(helm_release.cni_cilium[0].values[0]).cilium.routingMode == "tunnel" && !yamldecode(helm_release.cni_cilium[0].values[0]).cilium.autoDirectNodeRoutes
    error_message = "pod_routing = tunnel is Cilium's VXLAN"
  }
}

run "refuses_ceph_on_containers" {
  command = plan
  variables {
    ceph = { enabled = true }
  }
  expect_failures = [var.ceph]
}

run "refuses_a_ceph_timeout_without_a_unit" {
  command = plan
  variables {
    ceph = { timeout = "60" }
  }
  expect_failures = [var.ceph]
}

run "refuses_another_routing" {
  command = plan
  variables {
    pod_routing = "bgp"
  }
  expect_failures = [var.pod_routing]
}

# A distinct revision per release and a distinct generation, so each trigger
# shows exactly what it follows.
run "re_runs_each_check_on_its_own_triggers" {
  command = plan

  override_resource {
    target          = helm_release.cni_calico[0]
    override_during = plan
    values          = { metadata = { revision = 2, app_version = "", chart = "", first_deployed = 0, last_deployed = 0, name = "", namespace = "", notes = "", values = "", version = "" } }
  }
  override_resource {
    target          = helm_release.cni_calico_config[0]
    override_during = plan
    values          = { metadata = { revision = 3, app_version = "", chart = "", first_deployed = 0, last_deployed = 0, name = "", namespace = "", notes = "", values = "", version = "" } }
  }
  override_resource {
    target          = helm_release.cni_gate
    override_during = plan
    values          = { metadata = { revision = 4, app_version = "", chart = "", first_deployed = 0, last_deployed = 0, name = "", namespace = "", notes = "", values = "", version = "" } }
  }
  override_resource {
    target          = helm_release.metallb
    override_during = plan
    values          = { metadata = { revision = 5, app_version = "", chart = "", first_deployed = 0, last_deployed = 0, name = "", namespace = "", notes = "", values = "", version = "" } }
  }
  override_resource {
    target          = helm_release.metallb_config
    override_during = plan
    values          = { metadata = { revision = 7, app_version = "", chart = "", first_deployed = 0, last_deployed = 0, name = "", namespace = "", notes = "", values = "", version = "" } }
  }

  variables {
    cluster = merge(run.given.cluster, { generation = [11, "13"] })
  }

  assert {
    condition     = terraform_data.calico_crds[0].triggers_replace == 2 && terraform_data.metallb_webhook.triggers_replace == 5
    error_message = "the CRD and webhook waits follow their own release only"
  }
  assert {
    condition     = terraform_data.cluster_converged.triggers_replace == [11, "13"]
    error_message = "the convergence check follows the Cluster's generation and class revision only"
  }
  assert {
    condition     = terraform_data.cni_version.triggers_replace == [[2, 3], [11, "13"]] && terraform_data.gate_cni.triggers_replace == [[2, 3], 4, [11, "13"]]
    error_message = "the CNI's version check and Gate B follow the CNI's releases and the Cluster"
  }
  assert {
    condition     = terraform_data.gate_metallb.triggers_replace == [5, 7, [11, "13"]]
    error_message = "Gate A follows both MetalLB releases and the Cluster"
  }
}

run "cilium_in_place_of_calico" {
  command = plan

  variables {
    cluster = merge(run.given.cluster, { cni = "cilium" })
  }

  assert {
    condition     = length(helm_release.cni_calico) == 0 && length(helm_release.cni_calico_config) == 0 && length(helm_release.cni_cilium) == 1
    error_message = "one CNI"
  }
}

run "ceph_on_three_host_disks" {
  command = plan

  variables {
    cluster = merge(run.given.cluster, { node_type = "virtual-machine", host_disk_groups = 3 })
    ceph    = { enabled = true, values = { tests = { timeoutSeconds = 1200 } } }
  }

  assert {
    condition     = length(helm_release.rook_operator) == 1 && helm_release.rook_cluster[0].wait == false && yamldecode(helm_release.rook_cluster[0].values[0]).tests.timeoutSeconds == 1200
    error_message = "two releases, the second not waited for, with the caller's values"
  }
}

run "refuses_ceph_with_two_host_disks" {
  command = plan
  variables {
    cluster = merge(run.given.cluster, { node_type = "virtual-machine", host_disk_groups = 2 })
    ceph    = { enabled = true }
  }
  expect_failures = [var.ceph]
}

run "refuses_metallb_without_a_range" {
  command = plan
  variables {
    metallb = { l2 = { interface = "eth1" } }
  }
  expect_failures = [var.metallb]
}

run "refuses_a_range_that_is_not_first_last" {
  command = plan
  variables {
    metallb = { pool = { rangeV6 = "2001:db8:42:100::/120" } }
  }
  expect_failures = [var.metallb]
}

run "refuses_a_timeout_without_a_unit" {
  command = plan
  variables {
    helm_test_timeout = "900"
  }
  expect_failures = [var.helm_test_timeout]
}
