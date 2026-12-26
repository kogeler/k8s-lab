# workload_addons

The workload side of one workload cluster: the CNI the cluster was created for,
MetalLB, Ceph when asked for, the health check, and their acceptance. In order:

1. Calico (`charts/cni-calico`, a wait for its CRDs, `charts/cni-calico-config`) or
   Cilium (`charts/cni-cilium`);
2. on the management cluster, the Cluster chart's `helm test`: Cluster API has
   converged (topology applied, nothing rolling out or scaling, Available);
3. the CNI's own test (its version runs on every node), then Gate B
   (`charts/cni-gate`);
4. MetalLB (`charts/metallb`), a wait until its webhook answers, its configuration
   (`charts/metallb-config`), Gate A;
5. with `ceph.enabled`: `charts/rook-operator`, `charts/rook-cluster`, Gate C;
6. `charts/cluster-doctor`, which the upgrade gate uses, and its check.

The checks run again when their releases change (Helm revision) and when the
Cluster or its ClusterClass release changes (the Cluster's generation and its
`k8s-lab.io/class-revision` annotation).

The root configures `helm` for the workload cluster from
[modules/access](modules/access), which reads the connection on the
management cluster at plan time. The commands need `bash`, `python3`, `kubectl`
and `helm` on the runner.

Used by `tests/fixtures/terraform/workload/addons`.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
| ---- | ------- |
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.9 |
| <a name="requirement_helm"></a> [helm](#requirement\_helm) | >= 3.3 |

## Providers

| Name | Version |
| ---- | ------- |
| <a name="provider_helm"></a> [helm](#provider\_helm) | >= 3.3 |
| <a name="provider_terraform"></a> [terraform](#provider\_terraform) | n/a |

## Modules

No modules.

## Resources

| Name | Type |
| ---- | ---- |
| [helm_release.cluster_doctor](https://registry.terraform.io/providers/hashicorp/helm/latest/docs/resources/release) | resource |
| [helm_release.cni_calico](https://registry.terraform.io/providers/hashicorp/helm/latest/docs/resources/release) | resource |
| [helm_release.cni_calico_config](https://registry.terraform.io/providers/hashicorp/helm/latest/docs/resources/release) | resource |
| [helm_release.cni_cilium](https://registry.terraform.io/providers/hashicorp/helm/latest/docs/resources/release) | resource |
| [helm_release.cni_gate](https://registry.terraform.io/providers/hashicorp/helm/latest/docs/resources/release) | resource |
| [helm_release.metallb](https://registry.terraform.io/providers/hashicorp/helm/latest/docs/resources/release) | resource |
| [helm_release.metallb_config](https://registry.terraform.io/providers/hashicorp/helm/latest/docs/resources/release) | resource |
| [helm_release.rook_cluster](https://registry.terraform.io/providers/hashicorp/helm/latest/docs/resources/release) | resource |
| [helm_release.rook_operator](https://registry.terraform.io/providers/hashicorp/helm/latest/docs/resources/release) | resource |
| [terraform_data.calico_crds](https://registry.terraform.io/providers/hashicorp/terraform/latest/docs/resources/data) | resource |
| [terraform_data.cluster_converged](https://registry.terraform.io/providers/hashicorp/terraform/latest/docs/resources/data) | resource |
| [terraform_data.cni_version](https://registry.terraform.io/providers/hashicorp/terraform/latest/docs/resources/data) | resource |
| [terraform_data.gate_ceph](https://registry.terraform.io/providers/hashicorp/terraform/latest/docs/resources/data) | resource |
| [terraform_data.gate_cni](https://registry.terraform.io/providers/hashicorp/terraform/latest/docs/resources/data) | resource |
| [terraform_data.gate_metallb](https://registry.terraform.io/providers/hashicorp/terraform/latest/docs/resources/data) | resource |
| [terraform_data.healthy](https://registry.terraform.io/providers/hashicorp/terraform/latest/docs/resources/data) | resource |
| [terraform_data.metallb_webhook](https://registry.terraform.io/providers/hashicorp/terraform/latest/docs/resources/data) | resource |
| [terraform_data.rook_crds](https://registry.terraform.io/providers/hashicorp/terraform/latest/docs/resources/data) | resource |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_ceph"></a> [ceph](#input\_ceph) | Ceph through Rook: block volumes (StorageClass `ceph-block`, the default) and S3 buckets (`ceph-bucket`) on the host disks of the cluster's worker groups. `values` are overrides of charts/rook-cluster; `timeout` is the deadline of Gate C, which waits until Ceph is healthy. Deleting the cluster deletes the data. | <pre>object({<br/>    enabled = optional(bool, false)<br/>    values  = optional(any, {})<br/>    timeout = optional(string, "60m")<br/>  })</pre> | `{}` | no |
| <a name="input_cluster"></a> [cluster](#input\_cluster) | The workload Cluster as modules/access reads it: `name`, `namespace` (on the management cluster), `pod_cidrs` ([IPv4, IPv6]), `control_plane_endpoint` (`host`, `port`), `cni` (`calico` or `cilium`), `node_type`, `control_plane_count`, `host_disk_groups`, and `generation`, whose every change re-runs the convergence check and the gates. | <pre>object({<br/>    name                   = string<br/>    namespace              = string<br/>    pod_cidrs              = list(string)<br/>    control_plane_endpoint = object({ host = string, port = number })<br/>    cni                    = string<br/>    node_type              = string<br/>    control_plane_count    = number<br/>    host_disk_groups       = number<br/>    generation             = any<br/>  })</pre> | n/a | yes |
| <a name="input_helm_test_timeout"></a> [helm\_test\_timeout](#input\_helm\_test\_timeout) | Deadline of each gate (`helm test`); the wait for the machines before them has 45 minutes. | `string` | `"30m"` | no |
| <a name="input_kubeconfig"></a> [kubeconfig](#input\_kubeconfig) | Admin kubeconfig of the workload cluster for the commands of the gates (modules/access). | `string` | n/a | yes |
| <a name="input_metallb"></a> [metallb](#input\_metallb) | Values of charts/metallb-config: `pool.rangeV6` (required) is the cluster's VIP range on the external network. | `any` | n/a | yes |
| <a name="input_mgmt_kubeconfig_path"></a> [mgmt\_kubeconfig\_path](#input\_mgmt\_kubeconfig\_path) | Kubeconfig of the management cluster, where the convergence check runs (the handoff's `mgmt_kubeconfig_path`). | `string` | n/a | yes |
| <a name="input_pod_routing"></a> [pod\_routing](#input\_pod\_routing) | How Pods of different nodes reach each other, with either CNI: `direct` (routes over the internal network, no encapsulation) or `tunnel` (VXLAN). A change on a live cluster interrupts Pod traffic between nodes until the CNI runs everywhere with it. | `string` | `"direct"` | no |

## Outputs

No outputs.
<!-- END_TF_DOCS -->
