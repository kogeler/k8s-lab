"""Gate C's first step: Rook has finished with its cluster, and Ceph is healthy.

HEALTH_OK alone is also true in the moment before an upgraded operator starts to
roll the daemons. Rook labels each of their Deployments with its version once it
has updated it: all of them carry this chart's version and are up to date, the
CephCluster is Ready, Ceph is HEALTH_OK, and all of that twice, 30 seconds apart.

NAMESPACE, ROOK_VERSION, TIMEOUT (seconds) from the environment.
"""

import json
import os
import ssl
import sys
import time
import urllib.request

ACCOUNT = "/var/run/secrets/kubernetes.io/serviceaccount"
NAMESPACE, VERSION = os.environ["NAMESPACE"], os.environ["ROOK_VERSION"]


def items(path):
    with open(f"{ACCOUNT}/token", encoding="ascii") as token:
        request = urllib.request.Request("https://kubernetes.default.svc" + path, headers={"Authorization": f"Bearer {token.read()}"})
    with urllib.request.urlopen(request, timeout=20, context=ssl.create_default_context(cafile=f"{ACCOUNT}/ca.crt")) as response:
        return json.load(response)["items"]


def pending():
    clusters = items(f"/apis/ceph.rook.io/v1/namespaces/{NAMESPACE}/cephclusters")
    if not clusters:
        return ["no CephCluster"]
    status = clusters[0].get("status", {})
    found = []
    if status.get("phase") != "Ready":
        found.append(f"the CephCluster is {status.get('phase', 'new')}: {status.get('message', '')}")
    if status.get("ceph", {}).get("health") != "HEALTH_OK":
        found.append(f"Ceph is {status.get('ceph', {}).get('health', 'unknown')}: {', '.join(status.get('ceph', {}).get('details') or {})}")
    daemons = items(f"/apis/apps/v1/namespaces/{NAMESPACE}/deployments?labelSelector=rook-version")
    if not any(d["metadata"]["labels"].get("app") == "rook-ceph-osd" for d in daemons):
        found.append("no OSD")
    for daemon in daemons:
        name, version, wanted = daemon["metadata"]["name"], daemon["metadata"]["labels"]["rook-version"], daemon["spec"].get("replicas", 1)
        now = daemon.get("status", {})
        if version != VERSION:
            found.append(f"{name} is still of Rook {version}")
        elif now.get("updatedReplicas", 0) < wanted or now.get("readyReplicas", 0) < wanted:
            found.append(f"{name} is not ready")
    return found


def main():
    deadline, quiet, said = time.monotonic() + int(os.environ["TIMEOUT"]), 0, None
    while time.monotonic() < deadline:
        try:
            last = pending()
        except (OSError, KeyError, ValueError) as error:
            last = [f"{type(error).__name__}: {error}"]
        if last != said:
            print(time.strftime("%H:%M:%S"), "waiting: " + "; ".join(last) if last else "ready, once more in 30 seconds", flush=True)
            said = last
        quiet = 0 if last else quiet + 1
        if quiet == 2:
            print(f"Gate C: Rook {VERSION} has rolled out, Ceph is HEALTH_OK")
            return
        time.sleep(30 if quiet else 10)
    sys.exit("FAIL: Gate C: " + "; ".join(last))


if __name__ == "__main__":
    main()
