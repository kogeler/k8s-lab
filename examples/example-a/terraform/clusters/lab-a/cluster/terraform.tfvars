cluster = {
  name = "lab-a"
  # An upgrade is another version here and `make cluster addons`, after mgmt-1's.
  kubernetes_version = "v1.37.0"
  # One of k8s_lab_cluster_networks, for this cluster alone.
  network   = "lab-a"
  node_type = "virtual-machine"
  cni       = "calico"

  # cpu and memory_gib are limits: a machine takes memory as it needs it and gives back what it frees.
  # disk_gib is the root disk: the system, images, logs, emptyDir. All of a cluster's count
  # against the host's node pool, whether they are full or not (README.md).
  control_plane = { count = 3, cpu = 2, memory_gib = 4, disk_gib = 20 }

  # Four storage nodes, each with the volume of its own SSD (lxd_disk_sources of the playbook);
  # host_disk_media is ssd or hdd, and Ceph tunes itself by it.
  # A name stays with its disk: one group per disk.
  worker_groups = {
    storage-a = { count = 1, cpu = 4, memory_gib = 8, disk_gib = 40, host_disk = "ceph-a", host_disk_media = "ssd" }
    storage-b = { count = 1, cpu = 4, memory_gib = 8, disk_gib = 40, host_disk = "ceph-b", host_disk_media = "ssd" }
    storage-c = { count = 1, cpu = 4, memory_gib = 8, disk_gib = 40, host_disk = "ceph-c", host_disk_media = "ssd" }
    storage-d = { count = 1, cpu = 4, memory_gib = 8, disk_gib = 40, host_disk = "ceph-d", host_disk_media = "ssd" }
  }

  # Inside the cluster only; nothing else on the host may use them.
  pod_cidrs     = ["10.245.0.0/16", "fd42:91:2::/56"]
  service_cidrs = ["10.96.0.0/16", "fd42:91:3::/112"]
}

# Port 10443 of the host, on every IPv4 address of it, leads to the same port of the internal Traefik (../platform), whose
# address inside the cluster this is. Any port that is free on the host; not one of 20000-29999, where the
# API servers are. Who reaches it is up to the host's firewall. Without ../platform delete this.
ingress_proxy = {
  target_address = "10.91.0.200"
  ports          = { https = 10443 }
}
