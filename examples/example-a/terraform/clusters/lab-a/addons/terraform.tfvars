name = "lab-a"

# Addresses for this cluster's Services: a part of the external prefix (a placeholder of
# RFC 3849) that neither the router nor mgmt-1's range hands out.
metallb = {
  pool = {
    rangeV6 = "2001:db8:42:100::b00-2001:db8:42:100::bff"
    # In the cluster's own network, above LXD's DHCP (.2 to .199): for a Service that asks for one by name.
    # Not reachable from outside but through a port of the host (../cluster, ingress_proxy).
    internalRangeV4 = "10.91.0.200-10.91.0.209"
  }
}

# An OSD on every storage node, monitors on three of them. The daemons' memory leaves room for
# applications on nodes of 8 GiB: Rook's own values reserve 4 GiB for an OSD.
# An OSD sizes its caches by osd_memory_target, and Rook sets that to requests.memory: 2 GiB here. The
# limit of 3 GiB is headroom, since the target is no hard bound. Change the request to change the target; Rook
# prefers it to an osd_memory_target in cephConfig.
ceph = {
  enabled = true
  values = {
    rook-ceph-cluster = {
      cephClusterSpec = {
        resources = {
          osd = { requests = { cpu = "200m", memory = "2Gi" }, limits = { memory = "3Gi" } }
          mon = { requests = { cpu = "100m", memory = "512Mi" }, limits = { memory = "1Gi" } }
          mgr = { requests = { cpu = "100m", memory = "512Mi" }, limits = { memory = "1Gi" } }
        }
      }
    }
  }
}
