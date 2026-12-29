# Plan-mode tests with a mocked Helm provider: what the module hands the charts,
# what runs the upgrade gate, and which inputs it refuses.
#
# Terraform and OpenTofu run the same file. OpenTofu has no `override_during`: `make check` gives it a
# copy without those lines. It also wants every attribute of an overridden object, and knows no `var`
# in the variables of a run: these start from the outputs of the run `given`.

mock_provider "helm" {}
mock_provider "external" {
  mock_data "external" {
    defaults = { result = { attempt = "20260101T000000000000Z" } }
  }
}

variables {
  management = {
    lxd_host_address           = "192.0.2.10"
    cluster_namespace          = "capi-clusters"
    infrastructure_secret_name = "incus-identity"
    mgmt_kubeconfig_path       = "/nonexistent/mgmt.kubeconfig"
    storage_pool_name          = "capi-fast"
    node_disks_gib             = 300
    node_disks_media           = "ssd"
    slow_disk_tuning           = true
    vm_supported               = true
    cluster_networks           = { capi-one = { ipv4_address = "10.78.0.1/24", ipv6_address = "fd42:78:1::1/64" } }
  }
  backup_dir = "/nonexistent/backup"
  cluster = {
    name               = "k8s-lab-test"
    kubernetes_version = "v1.37.0"
    network            = "capi-one"
    pod_cidrs          = ["10.244.0.0/16", "fd42:77:2::/56"]
    service_cidrs      = ["10.96.0.0/16", "fd42:77:3::/112"]
  }
}

# The variables above, as outputs.
run "given" {
  module {
    source = "./tests/given"
  }
}

run "hands_the_charts_their_values" {
  command = plan

  override_resource {
    target          = helm_release.capi_cluster_class
    override_during = plan
    values          = { metadata = { revision = 4, app_version = "", chart = "", first_deployed = 0, last_deployed = 0, name = "", namespace = "", notes = "", values = "", version = "" } }
  }
  # Makes the computed attributes the configuration leaves unset known at plan
  # time (`atomic` among them).
  override_resource {
    target          = helm_release.capi_workload_cluster
    override_during = plan
    values          = {}
  }

  variables {
    cluster_class_values = { cluster = { name = "ignored" }, worker = { profilesExtra = ["site"] } }
    api_proxy            = { port = 24000, infrastructureSecretName = "ignored" }
  }

  assert {
    condition     = helm_release.capi_cluster_class.name == "k8s-lab-test-class" && helm_release.capi_workload_cluster.name == "k8s-lab-test"
    error_message = "releases are named after the cluster"
  }
  assert {
    # Rolling back a failed topology change would ask for a Kubernetes downgrade.
    condition     = helm_release.capi_cluster_class.atomic == true && helm_release.capi_workload_cluster.atomic != true
    error_message = "the class release is atomic, the Cluster release is not"
  }
  assert {
    condition = (helm_release.capi_cluster_class.version == yamldecode(file("${path.module}/../../../charts/capi-cluster-class/Chart.yaml")).version
    && helm_release.capi_workload_cluster.version == yamldecode(file("${path.module}/../../../charts/capi-workload-cluster/Chart.yaml")).version)
    error_message = "chart versions come from Chart.yaml"
  }
  assert {
    # Helm merges in order: the overrides first, the module's own values last.
    condition = (yamldecode(helm_release.capi_cluster_class.values[0]).worker.profilesExtra == ["site"]
      && yamldecode(helm_release.capi_cluster_class.values[1]) == {
        cluster        = { name = "k8s-lab-test" }
        capn           = { infrastructureSecretName = "incus-identity" }
        nodeType       = "container"
        storagePool    = "capi-fast"
        rootDiskMedia  = "ssd"
        slowDiskTuning = true
        network        = "capi-one"
        kubeProxy      = { enabled = true }
        controlPlane   = { flavor = "c2-m4", diskGiB = 20 }
        workerGroups   = [{ name = "default", flavor = "c2-m4", diskGiB = 20 }]
    })
    error_message = "class overrides come first, the values the module owns last; sizes and groups have defaults"
  }
  assert {
    condition = yamldecode(helm_release.capi_workload_cluster.values[0]) == {
      cluster        = { name = "k8s-lab-test", classRevision = 4, gate = "${local.change}.20260101T000000000000Z", nodeType = "container", cni = "calico", network = "capi-one", hostDiskGroups = 0, diskGiB = 145 }
      kubernetes     = { version = "v1.37.0" }
      topology       = { controlPlane = { replicas = 3 }, workerGroups = [{ name = "default", replicas = 2 }] }
      clusterNetwork = { pods = { cidrBlocks = ["10.244.0.0/16", "fd42:77:2::/56"] }, services = { cidrBlocks = ["10.96.0.0/16", "fd42:77:3::/112"] } }
      apiProxy       = { port = 24000, infrastructureSecretName = "incus-identity" }
      ingressProxy   = { ports = {} }
    }
    error_message = "the Cluster chart gets the cluster's values, the class release's revision and the API overrides, with the cluster's own identity Secret"
  }
  assert {
    condition     = terraform_data.upgrade_preflight.triggers_replace == { change = local.change, attempt = "20260101T000000000000Z" }
    error_message = "the gate before follows the change and the attempt that brings it"
  }
}

run "virtual_machines_with_host_disks_and_cilium" {
  command = plan

  variables {
    cluster = {
      name               = "k8s-lab-test"
      kubernetes_version = "v1.36.4"
      network            = "capi-one"
      node_type          = "virtual-machine"
      cni                = "cilium"
      control_plane      = { memory_gib = 3 }
      worker_groups = {
        storage-a = { cpu = 4, memory_gib = 6, disk_gib = 30, host_disk = "ceph-a" }
        storage-b = { cpu = 4, memory_gib = 6, disk_gib = 30, host_disk = "ceph-b", host_disk_media = "hdd" }
      }
      pod_cidrs     = ["10.244.0.0/16", "fd42:77:2::/56"]
      service_cidrs = ["10.96.0.0/16", "fd42:77:3::/112"]
    }
  }

  assert {
    condition     = yamldecode(helm_release.capi_cluster_class.values[1]).kubeProxy.enabled == false
    error_message = "Cilium replaces kube-proxy"
  }
  assert {
    condition = (yamldecode(helm_release.capi_cluster_class.values[1]).workerGroups[0]
    == { name = "storage-a", flavor = "c4-m6", diskGiB = 30, hostDisk = "ceph-a", hostDiskMedia = "ssd" })
    error_message = "a group's size and host disk reach the class"
  }
  assert {
    condition     = contains(local.gate_arguments, "--converge-timeout=120m")
    error_message = "a rollout of storage nodes gets more time"
  }
  assert {
    condition     = contains(local.gate_arguments, "--disk-gib=145") && contains(local.gate_arguments, "--node-disks-gib=300")
    error_message = "4 control planes of 20 GiB (one more while they roll), two storage nodes of 30 (none more), the load balancer's 5"
  }
}

run "refuses_a_network_the_host_does_not_have" {
  command = plan
  variables {
    cluster = merge(run.given.cluster, { network = "capi-int" })
  }
  expect_failures = [var.cluster]
}

run "refuses_an_even_control_plane" {
  command = plan
  variables {
    cluster = merge(run.given.cluster, { control_plane = { count = 2 } })
  }
  expect_failures = [var.cluster]
}

run "refuses_a_disk_that_holds_no_node" {
  command = plan
  variables {
    cluster = merge(run.given.cluster, { worker_groups = { default = { count = 2, disk_gib = 5 } } })
  }
  expect_failures = [var.cluster]
}

run "refuses_a_single_worker" {
  command = plan
  variables {
    cluster = merge(run.given.cluster, { worker_groups = { default = { count = 1 } } })
  }
  expect_failures = [var.cluster]
}

run "refuses_a_group_name_kubernetes_rejects" {
  command = plan
  variables {
    cluster = merge(run.given.cluster, { worker_groups = { Big = { count = 2 } } })
  }
  expect_failures = [var.cluster]
}

run "refuses_single_stack_cidrs" {
  command = plan
  variables {
    cluster = merge(run.given.cluster, { service_cidrs = ["10.96.0.0/16"] })
  }
  expect_failures = [var.cluster]
}

run "refuses_a_malformed_cidr" {
  command = plan
  variables {
    cluster = merge(run.given.cluster, { pod_cidrs = ["300.0.0.0/8", "fd42:77:2::/56"] })
  }
  expect_failures = [var.cluster]
}

run "refuses_a_version_without_a_patch" {
  command = plan
  variables {
    cluster = merge(run.given.cluster, { kubernetes_version = "v1.37" })
  }
  expect_failures = [var.cluster]
}

run "refuses_cilium_on_containers" {
  command = plan
  variables {
    cluster = merge(run.given.cluster, { cni = "cilium" })
  }
  expect_failures = [var.cluster]
}

run "refuses_an_unknown_medium" {
  command = plan
  variables {
    cluster = merge(run.given.cluster, { node_type = "virtual-machine", worker_groups = { a = { host_disk = "ceph-a", host_disk_media = "nvme" }, b = {} } })
  }
  expect_failures = [var.cluster]
}

run "refuses_a_host_disk_on_containers" {
  command = plan
  variables {
    cluster = merge(run.given.cluster, { worker_groups = { a = { host_disk = "ceph-a" }, b = {} } })
  }
  expect_failures = [var.cluster]
}

run "refuses_two_machines_on_one_host_disk" {
  command = plan
  variables {
    cluster = merge(run.given.cluster, { node_type = "virtual-machine", worker_groups = { a = { count = 2, host_disk = "ceph-a" } } })
  }
  expect_failures = [var.cluster]
}

run "refuses_a_host_disk_given_as_a_path" {
  command = plan
  variables {
    cluster = merge(run.given.cluster, { node_type = "virtual-machine", worker_groups = { a = { host_disk = "/dev/vg1/a" }, b = {} } })
  }
  expect_failures = [var.cluster]
}

run "refuses_a_host_disk_named_twice" {
  command = plan
  variables {
    cluster = merge(run.given.cluster, { node_type = "virtual-machine", worker_groups = { a = { host_disk = "ceph-a" }, b = { host_disk = "ceph-a" } } })
  }
  expect_failures = [var.cluster]
}

run "host_ports_into_the_cluster" {
  command = plan
  override_resource {
    target          = helm_release.capi_cluster_class
    override_during = plan
    values          = { metadata = { revision = 1, app_version = "", chart = "", first_deployed = 0, last_deployed = 0, name = "", namespace = "", notes = "", values = "", version = "" } }
  }
  variables {
    ingress_proxy = { listen_address = "192.0.2.10", target_address = "10.77.0.200", ports = { http = 80 }, proxy_protocol = true }
  }
  assert {
    condition = (yamldecode(helm_release.capi_workload_cluster.values[0]).ingressProxy
    == { listenAddress = "192.0.2.10", targetAddress = "10.77.0.200", proxyProtocol = true, ports = { http = 80 } })
    error_message = "the Cluster chart gets the host ports"
  }
}

run "host_ports_listen_on_every_ipv4_address_by_default" {
  command = plan
  override_resource {
    target          = helm_release.capi_cluster_class
    override_during = plan
    values          = { metadata = { revision = 1, app_version = "", chart = "", first_deployed = 0, last_deployed = 0, name = "", namespace = "", notes = "", values = "", version = "" } }
  }
  variables {
    ingress_proxy = { target_address = "10.77.0.200", ports = { https = 10443 } }
  }
  assert {
    condition     = yamldecode(helm_release.capi_workload_cluster.values[0]).ingressProxy.listenAddress == "0.0.0.0"
    error_message = "without listen_address a host port listens on 0.0.0.0"
  }
}

run "refuses_a_host_port_out_of_range" {
  command = plan
  variables {
    ingress_proxy = { listen_address = "192.0.2.10", target_address = "10.77.0.200", ports = { http = 70000 } }
  }
  expect_failures = [var.ingress_proxy]
}

run "refuses_virtual_machines_without_kvm" {
  command = plan
  variables {
    management = merge(run.given.management, { vm_supported = false })
    cluster    = merge(run.given.cluster, { node_type = "virtual-machine" })
  }
  expect_failures = [var.cluster]
}

run "refuses_a_host_port_twice" {
  command = plan
  variables {
    ingress_proxy = { listen_address = "192.0.2.10", target_address = "10.77.0.200", ports = { a = 80, b = 80 } }
  }
  expect_failures = [var.ingress_proxy]
}

run "refuses_an_ipv6_host_address" {
  command = plan
  variables {
    ingress_proxy = { listen_address = "2001:db8::1", target_address = "10.77.0.200", ports = { a = 80 } }
  }
  expect_failures = [var.ingress_proxy]
}

run "refuses_a_pod_network_outside_of_ula" {
  command = plan
  variables {
    cluster = merge(run.given.cluster, { pod_cidrs = ["10.244.0.0/16", "2001:db8:1::/56"] })
  }
  expect_failures = [var.cluster]
}

run "refuses_an_unknown_node_type" {
  command = plan
  variables {
    cluster = merge(run.given.cluster, { node_type = "microvm" })
  }
  expect_failures = [var.cluster]
}
