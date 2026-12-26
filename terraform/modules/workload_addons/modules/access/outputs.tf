output "cluster" {
  description = "`name`, `namespace`, `pod_cidrs`, `control_plane_endpoint`, `cni`, `node_type`, `control_plane_count` and `host_disk_groups` of the Cluster, and `generation`: the Cluster's generation and its ClusterClass release's revision, which change with every change of the topology or a template."
  value = {
    name                   = var.cluster_name
    namespace              = var.namespace
    pod_cidrs              = local.cluster.spec.clusterNetwork.pods.cidrBlocks
    control_plane_endpoint = { host = local.cluster.spec.controlPlaneEndpoint.host, port = local.cluster.spec.controlPlaneEndpoint.port }
    cni                    = local.cluster.metadata.annotations["k8s-lab.io/cni"]
    node_type              = local.cluster.metadata.annotations["k8s-lab.io/node-type"]
    control_plane_count    = local.cluster.spec.topology.controlPlane.replicas
    host_disk_groups       = tonumber(local.cluster.metadata.annotations["k8s-lab.io/host-disk-groups"])
    generation = [
      local.cluster.metadata.generation,
      local.cluster.metadata.annotations["k8s-lab.io/class-revision"],
    ]
  }
}

output "api_server_url" {
  description = "The published API server."
  value       = data.external.api.result.url
}

output "kubeconfig" {
  description = "The admin kubeconfig of the cluster, pointed at the published API server."
  sensitive   = true
  value = yamlencode(merge(local.source, {
    clusters = [{
      name    = local.source.clusters[0].name
      cluster = merge(local.source.clusters[0].cluster, { server = data.external.api.result.url, "tls-server-name" = local.tls_server_name })
    }]
  }))
}

output "kubernetes" {
  description = "The same connection as an object for a provider's `kubernetes` block (`helm`)."
  sensitive   = true
  value = {
    host                   = data.external.api.result.url
    tls_server_name        = local.tls_server_name
    cluster_ca_certificate = base64decode(local.source.clusters[0].cluster["certificate-authority-data"])
    client_certificate     = base64decode(local.source.users[0].user["client-certificate-data"])
    client_key             = base64decode(local.source.users[0].user["client-key-data"])
  }
}
