"""Ready while the OSD on this node is: what lets storage nodes drain one after the other.

Rook's budgets alone do not. It takes a down OSD out of the count after a minute when Ceph calls
its data clean, and Ceph says so for as long as the manager daemon that knew better is away: it
may have left with the same node.

A Deployment has one Pod of this on every node with an OSD, its budget lets one be missing, and
Cluster API evicts it before anything else on a node (MachineDrainRule). The successor of a node
has a Ready one only once its OSD runs there; until then no other storage node loses a Pod.

Python's standard library only. NAMESPACE and NODE from the environment.
"""

import json
import os
import pathlib
import ssl
import time
import urllib.request

ACCOUNT = "/var/run/secrets/kubernetes.io/serviceaccount"
READY = pathlib.Path("/run/guard/ready")
PODS = f"/api/v1/namespaces/{os.environ['NAMESPACE']}/pods?labelSelector=app%3Drook-ceph-osd&fieldSelector=spec.nodeName%3D{os.environ['NODE']}"
# The API server may be replaced meanwhile.
PATIENCE = 6


def osd_ready():
    with open(f"{ACCOUNT}/token", encoding="ascii") as token:
        request = urllib.request.Request("https://kubernetes.default.svc" + PODS, headers={"Authorization": f"Bearer {token.read()}"})
    with urllib.request.urlopen(request, timeout=5, context=ssl.create_default_context(cafile=f"{ACCOUNT}/ca.crt")) as response:
        pods = json.load(response)["items"]
    return any(c["type"] == "Ready" and c["status"] == "True"
               for pod in pods if not pod["metadata"].get("deletionTimestamp") for c in pod["status"].get("conditions", []))


def main():
    failures = 0
    while True:
        try:
            now, failures = osd_ready(), 0
        except (OSError, KeyError, ValueError) as error:
            failures += 1
            print(f"will try again: {type(error).__name__}: {error}", flush=True)
            now = READY.exists() and failures < PATIENCE
        if now != READY.exists():
            print(f"the OSD on this node is {'ready' if now else 'not ready'}", flush=True)
            READY.touch() if now else READY.unlink()
        time.sleep(3)


if __name__ == "__main__":
    main()
