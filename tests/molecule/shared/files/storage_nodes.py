"""How few storage nodes were Ready at once, sampled every 5 seconds.

storage_nodes.py <kubeconfig> <result file>; runs while <result file>.run exists.
"""

import json
import pathlib
import subprocess
import sys
import time

kubeconfig, result = sys.argv[1], pathlib.Path(sys.argv[2])
running = result.with_name(result.name + ".run")
running.touch()
state = {"fewest_ready": 99, "samples": 0, "nodes_seen": []}
while running.exists():
    out = subprocess.run(["kubectl", "--kubeconfig", kubeconfig, "--request-timeout=10s", "get", "nodes", "-o", "json"], capture_output=True, text=True)
    # An API server being replaced says nothing about the storage nodes.
    if out.returncode == 0:
        ready = []
        for node in json.loads(out.stdout)["items"]:
            if node["metadata"]["labels"].get("node.cluster.x-k8s.io/group", "").startswith("storage-"):
                if any(c["type"] == "Ready" and c["status"] == "True" for c in node["status"]["conditions"]):
                    ready.append(node["metadata"]["name"])
        state["fewest_ready"] = min(state["fewest_ready"], len(ready))
        state["samples"] += 1
        state["nodes_seen"] = sorted(set(state["nodes_seen"]) | set(ready))
        result.write_text(json.dumps(state), encoding="ascii")
    time.sleep(5)
