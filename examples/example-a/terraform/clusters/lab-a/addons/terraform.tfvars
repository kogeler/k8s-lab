name = "lab-a"

# Addresses for this cluster's Services: a part of the external prefix (a placeholder of
# RFC 3849) that neither the router nor mgmt-1's range hands out.
metallb = {
  pool = { rangeV6 = "2001:db8:42:100::b00-2001:db8:42:100::bff" }
}

# An OSD on every storage node, monitors on three of them. The daemons' memory leaves room for
# applications on nodes of 8 GiB: Rook's own values reserve 4 GiB for an OSD.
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
