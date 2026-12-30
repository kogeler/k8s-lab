# workload_cluster

The management side of one workload cluster: its ClusterClass and its Cluster,
two Helm releases of `charts/capi-cluster-class` and
`charts/capi-workload-cluster` on the management cluster, between the two halves
of the upgrade gate (`tools/cluster_upgrade.py`).

- A first apply returns once the cluster's API server is published on the LXD
  host and answers.
- A change of the version, a template or a worker group passes the gate first
  (nothing has changed when it refuses), saves etcd to `backup_dir`, and
  returns when the rollout is over and the cluster is as healthy as before.
- A change of counts returns when the machines are in, or gone.
- The node type, the CNI, the network and the CIDRs of a live cluster do not change.

The commands need `bash`, `python3`, `kubectl`, `helm` and `openssl` on the runner.
The module declares no provider: the root configures `helm` for the management
cluster. The add-ons live in a second root ([workload_addons](../workload_addons)), so
a change here never leaves a workload provider unconfigured at plan time.

Used by `tests/fixtures/terraform/workload/cluster`.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
| ---- | ------- |
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.9 |
| <a name="requirement_external"></a> [external](#requirement\_external) | >= 2.3 |
| <a name="requirement_helm"></a> [helm](#requirement\_helm) | >= 3.3 |

## Providers

| Name | Version |
| ---- | ------- |
| <a name="provider_external"></a> [external](#provider\_external) | >= 2.3 |
| <a name="provider_helm"></a> [helm](#provider\_helm) | >= 3.3 |
| <a name="provider_terraform"></a> [terraform](#provider\_terraform) | n/a |

## Modules

No modules.

## Resources

| Name | Type |
| ---- | ---- |
| [helm_release.capi_cluster_class](https://registry.terraform.io/providers/hashicorp/helm/latest/docs/resources/release) | resource |
| [helm_release.capi_workload_cluster](https://registry.terraform.io/providers/hashicorp/helm/latest/docs/resources/release) | resource |
| [terraform_data.scaled](https://registry.terraform.io/providers/hashicorp/terraform/latest/docs/resources/data) | resource |
| [terraform_data.upgrade_gate](https://registry.terraform.io/providers/hashicorp/terraform/latest/docs/resources/data) | resource |
| [terraform_data.upgrade_preflight](https://registry.terraform.io/providers/hashicorp/terraform/latest/docs/resources/data) | resource |
| [external_external.attempt](https://registry.terraform.io/providers/hashicorp/external/latest/docs/data-sources/external) | data source |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_api_proxy"></a> [api\_proxy](#input\_api\_proxy) | Overrides of the API publication on the LXD host, as the values `apiProxy` of charts/capi-workload-cluster (e.g. `listenAddress`, `port`). | `any` | `{}` | no |
| <a name="input_backup_dir"></a> [backup\_dir](#input\_backup\_dir) | Directory on this machine for the etcd snapshot taken before every upgrade (`<backup_dir>/<cluster>/<time>-<from>-<to>/`). It holds every Secret of the cluster; nothing in it is ever deleted. | `string` | n/a | yes |
| <a name="input_cluster"></a> [cluster](#input\_cluster) | The workload cluster. `node_type` is what every node is, `container` (unprivileged LXC) or<br/>`virtual-machine`; `cni` is `calico` or `cilium` (virtual machines only); neither changes on a<br/>live cluster. `network` is the cluster's own internal network, a name of `k8s_lab_cluster_networks`<br/>of the management side that no other cluster uses: the clusters do not reach each other, and<br/>`mgmt-1` reaches this one's API server only; it is fixed for the cluster's life. A worker group is a set of machines of one size; `host_disk`, the<br/>name of a block device in `lxd_disk_sources` of the LXD host, goes to the group's single virtual<br/>machine (Ceph); `host_disk_media`, `ssd` or `hdd`, says what it is on, for a virtual machine cannot see it. `disk_gib` is a node's<br/>root disk; all disks of all clusters, with one more node per group while it rolls, fit into the<br/>host's node pool, or the plan is refused. CIDRs are [IPv4, IPv6]. | <pre>object({<br/>    name               = string<br/>    kubernetes_version = string<br/>    network            = string<br/>    node_type          = optional(string, "container")<br/>    cni                = optional(string, "calico")<br/>    control_plane = optional(object({<br/>      count      = optional(number, 3)<br/>      cpu        = optional(number, 2)<br/>      memory_gib = optional(number, 4)<br/>      disk_gib   = optional(number, 20)<br/>    }), {})<br/>    worker_groups = optional(map(object({<br/>      count           = optional(number, 1)<br/>      cpu             = optional(number, 2)<br/>      memory_gib      = optional(number, 4)<br/>      disk_gib        = optional(number, 20)<br/>      host_disk       = optional(string)<br/>      host_disk_media = optional(string, "ssd")<br/>    })), { default = { count = 2 } })<br/>    pod_cidrs     = list(string)<br/>    service_cidrs = list(string)<br/>  })</pre> | n/a | yes |
| <a name="input_cluster_class_values"></a> [cluster\_class\_values](#input\_cluster\_class\_values) | Overrides of the values of charts/capi-cluster-class (images, profiles, devices, kubeadm arguments and commands of control plane, workers and load balancer). A change renames the templates it touches, and the machines roll; CAPN never replaces an existing load balancer, so load-balancer values reach only a new cluster. | `any` | `{}` | no |
| <a name="input_ingress_proxy"></a> [ingress\_proxy](#input\_ingress\_proxy) | Host ports that lead into the cluster, off by default: each of `ports` (name = port, any that is free on the host) of the host address `listen_address` (every IPv4 address by default; the host's firewall says who reaches it) goes through the cluster's load-balancer instance to the same port of `target_address`, an address of the cluster's internal MetalLB range (`metallb.pool.internalRangeV4` of the add-on root) that the ingress controller's Service asks for. With `proxy_protocol` the target gets the client's address in a PROXY header and must expect one. | <pre>object({<br/>    listen_address = optional(string, "0.0.0.0")<br/>    target_address = string<br/>    ports          = map(number)<br/>    proxy_protocol = optional(bool, false)<br/>  })</pre> | `null` | no |
| <a name="input_management"></a> [management](#input\_management) | The management side, as its handoff file `handoff.json` describes it. `cluster_namespace` holds the CAPN identity Secret `infrastructure_secret_name`; `mgmt_kubeconfig_path` is a path on this machine. | <pre>object({<br/>    lxd_host_address           = string<br/>    cluster_namespace          = string<br/>    infrastructure_secret_name = string<br/>    mgmt_kubeconfig_path       = string<br/>    storage_pool_name          = string<br/>    node_disks_gib             = number<br/>    node_disks_media           = string<br/>    slow_disk_tuning           = bool<br/>    vm_supported               = bool<br/>    cluster_networks           = map(any)<br/>  })</pre> | n/a | yes |
| <a name="input_upgrade_timeout"></a> [upgrade\_timeout](#input\_upgrade\_timeout) | How long a rollout may take before the gate gives up (the rollout itself goes on); null = 45m, with host disks 120m. | `string` | `null` | no |

## Outputs

No outputs.
<!-- END_TF_DOCS -->
