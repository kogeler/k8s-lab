"""What Ceph's daemons take on each storage node while something writes.

ceph_memory.py <kubeconfig> <seconds>: the most of each daemon and of each node's sum, sampled every
five seconds from the kubelets, in MiB; containers of the namespace that were killed for memory.
"""

import json
import subprocess
import sys
import time

kubeconfig, seconds = sys.argv[1], int(sys.argv[2])


def get(*arguments):
    out = subprocess.run(["kubectl", "--kubeconfig", kubeconfig, "--request-timeout=20s", "get", *arguments], capture_output=True, text=True)
    return json.loads(out.stdout) if out.returncode == 0 else None


nodes = [n["metadata"]["name"] for n in get("nodes", "-o", "json")["items"] if n["metadata"]["labels"].get("node.cluster.x-k8s.io/group", "").startswith("storage-")]
most, daemons, available = {}, {}, {}
end = time.monotonic() + seconds
while time.monotonic() < end:
    for node in nodes:
        stats = get("--raw", f"/api/v1/nodes/{node}/proxy/stats/summary")
        if not stats:
            continue
        pods = {p["podRef"]["name"]: p.get("memory", {}).get("workingSetBytes", 0) // 2**20 for p in stats["pods"] if p["podRef"]["namespace"] == "rook-ceph"}
        most[node] = max(most.get(node, 0), sum(pods.values()))
        available[node] = min(available.get(node, 10**9), stats["node"]["memory"]["availableBytes"] // 2**20)
        for pod, size in pods.items():
            kind = "-".join(pod.split("-")[:3])
            daemons[kind] = max(daemons.get(kind, 0), size)
    time.sleep(5)
killed = [f"{p['metadata']['name']}/{c['name']}" for p in get("pods", "-n", "rook-ceph", "-o", "json")["items"] for c in p["status"].get("containerStatuses", [])
          if "OOMKilled" in (c.get("lastState", {}).get("terminated", {}).get("reason"), c["state"].get("terminated", {}).get("reason"))]
print(json.dumps({"rook_ceph_mib_per_node": most, "least_available_mib": available, "daemon_mib": daemons, "killed": killed}))
