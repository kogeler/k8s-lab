"""Is this cluster's platform healthy enough to change it?

`doctor.py check` runs the platform checks. `doctor.py record` runs them and,
when they pass, writes the workloads that are ready and the volumes that are
bound into the ConfigMap BASELINE. `doctor.py compare` runs them, requires the
recorded state again and, when it is there, clears the record. Every finding
blocks; each names the section of doc/runbooks/repair-cluster.md that
fixes it. A workload that was broken before an upgrade is no finding: it is the
platform that must be healthy, not every experiment on it.

Reads only, except for the ConfigMap. Python's standard library only.
"""

import datetime
import http.client
import json
import os
import re
import socket
import ssl
import sys
import time
import urllib.error
import urllib.request

ACCOUNT = "/var/run/secrets/kubernetes.io/serviceaccount"
NAMESPACE = os.environ["NAMESPACE"]
BASELINE = os.environ["BASELINE"]
TIMEOUT = int(os.environ["TIMEOUT"])
# Ceph averages its heartbeats over 15 minutes: one interruption of the network
# (a CNI that restarts in another mode) keeps it in HEALTH_WARN for that long.
CEPH_TIMEOUT = max(TIMEOUT, 1200)
# Namespaces of the platform; one that does not exist is not installed here.
SYSTEM = {
    "kube-system", "tigera-operator", "calico-system", "metallb-system", "rook-ceph", "cert-manager",
    "capi-system", "capi-kubeadm-bootstrap-system", "capi-kubeadm-control-plane-system", "capn-system",
}
KINDS = {"Deployment": "deployments", "StatefulSet": "statefulsets", "DaemonSet": "daemonsets"}


def read(path):
    with open(path, encoding="utf-8") as handle:
        return handle.read().strip()


TLS = ssl.create_default_context(cafile=f"{ACCOUNT}/ca.crt")


def call(path, method="GET", body=None, base="https://kubernetes.default.svc", context=TLS):
    # The token is read on every call: the kubelet renews it.
    headers = {"Authorization": f"Bearer {read(ACCOUNT + '/token')}"}
    if body is not None:
        headers["Content-Type"] = "application/merge-patch+json"
        body = json.dumps(body).encode()
    request = urllib.request.Request(base + path, data=body, method=method, headers=headers)
    with urllib.request.urlopen(request, context=context, timeout=20) as response:
        return response.read().decode()


def items(path):
    return json.loads(call(path))["items"]


def of_a_test(item):
    """What a failed `helm test` left behind is neither platform nor application."""
    return "test" in (item["metadata"].get("annotations") or {}).get("helm.sh/hook", "")


def name(item):
    return f"{item['metadata'].get('namespace', '')}/{item['metadata']['name']}".lstrip("/")


def condition(item, kind):
    return next((c["status"] for c in item.get("status", {}).get("conditions", []) if c["type"] == kind), "missing")


def ready(kind, item):
    status, spec = item.get("status", {}), item["spec"]
    if status.get("observedGeneration", 0) < item["metadata"]["generation"]:
        return False
    if kind == "DaemonSet":
        wanted = status.get("desiredNumberScheduled", 0)
        return status.get("numberReady", 0) >= wanted and status.get("updatedNumberScheduled", 0) >= wanted
    wanted = spec.get("replicas", 1)
    return status.get("readyReplicas", 0) >= wanted and status.get("updatedReplicas", 0) >= wanted


def workloads(applications=False):
    """Whether each workload is ready; `applications`: only what people deployed.

    What an operator makes (it has an owner) comes and goes with the nodes, as
    Rook's monitors do; the platform's namespaces have their own check.
    """
    return {f"{kind} {name(i)}": ready(kind, i) for kind, plural in KINDS.items() for i in items(f"/apis/apps/v1/{plural}")
            if not of_a_test(i) and (not applications or (i["metadata"]["namespace"] not in SYSTEM and not i["metadata"].get("ownerReferences")))}


def volumes():
    return {name(i): (i.get("status", {}).get("phase", ""), i["spec"].get("volumeName", ""))
            for i in items("/api/v1/persistentvolumeclaims")}


# ---- the checks: each yields (finding, does it heal by itself, runbook section)

def nodes():
    for node in items("/api/v1/nodes"):
        if condition(node, "Ready") != "True":
            yield f"node {name(node)} is not Ready", "a worker without a host disk is replaced after 15 minutes", "node-not-ready"
        if node["spec"].get("unschedulable"):
            yield f"node {name(node)} is cordoned", "no", "node-cordoned"


def platform():
    for workload, is_ready in workloads().items():
        if workload.split()[1].split("/")[0] in SYSTEM and not is_ready:
            yield f"{workload} is not fully ready", "usually, once its Pods can start", "platform-component"
    for pod in items("/api/v1/namespaces/kube-system/pods?labelSelector=tier%3Dcontrol-plane"):
        if condition(pod, "Ready") != "True":
            yield f"static Pod {name(pod)} is not Ready", "a broken control-plane machine is replaced after 15 minutes", "control-plane"


def budgets():
    for budget in items("/apis/policy/v1/poddisruptionbudgets"):
        status = budget.get("status", {})
        if status.get("expectedPods", 0) > 0 and status.get("disruptionsAllowed", 0) < 1:
            yield (f"PodDisruptionBudget {name(budget)} allows no eviction ({status.get('currentHealthy')} healthy,"
                   f" {status.get('desiredHealthy')} required): a node with its Pods never drains", "no", "disruption-budget")


def removed_apis():
    minor = int(re.match(r"\d+", json.loads(call("/version"))["minor"]).group())
    # Each API server counts what it served itself; its certificate names kubernetes.default.svc.
    requested = set()
    for slice_ in items("/apis/discovery.k8s.io/v1/namespaces/default/endpointslices?labelSelector=kubernetes.io%2Fservice-name%3Dkubernetes"):
        for endpoint in slice_.get("endpoints") or []:
            requested |= deprecated(endpoint["addresses"][0], slice_["ports"][0]["port"])
    for group, version, resource, removed in sorted(requested):
        if removed and int(removed.split(".")[1]) <= minor + 1:
            yield (f"something uses {resource}.{version}.{group}, which Kubernetes {removed} removes", "no", "removed-api")


def deprecated(address, port):
    connection = http.client.HTTPSConnection("kubernetes.default.svc", port, context=TLS, timeout=20)
    # Dial the endpoint, verify the Service's name.
    connection._create_connection = lambda _, timeout, *rest: socket.create_connection((address, port), timeout)
    connection.request("GET", "/metrics", headers={"Authorization": f"Bearer {read(ACCOUNT + '/token')}"})
    response = connection.getresponse()
    text = response.read().decode()
    if response.status != 200:
        raise OSError(f"/metrics of the API server {address} answered {response.status}")
    found = set()
    for line in text.splitlines():
        if line.startswith("apiserver_requested_deprecated_apis{") and float(line.rsplit(" ", 1)[1]) > 0:
            labels = dict(re.findall(r'(\w+)="([^"]*)"', line))
            found.add((labels["group"], labels["version"], labels["resource"], labels["removed_release"]))
    return found


def lost_volumes():
    for claim, (phase, _) in volumes().items():
        if phase == "Lost":
            yield f"PersistentVolumeClaim {claim} lost its volume", "no", "volume"


def ceph():
    try:
        clusters = items("/apis/ceph.rook.io/v1/cephclusters")
    except urllib.error.HTTPError as error:
        if error.code == 404:
            return
        raise
    for cluster in clusters:
        state = cluster.get("status", {}).get("ceph", {})
        if state.get("health") != "HEALTH_OK":
            yield (f"CephCluster {name(cluster)} is {state.get('health', 'unknown')}: {', '.join(state.get('details') or {}) or 'no details'}",
                   "recovery after a node was replaced does", "ceph")
        # Rook asks Ceph every minute; an old answer says nothing.
        checked = datetime.datetime.fromisoformat(state.get("lastChecked", "1970-01-01T00:00:00Z"))
        age = (datetime.datetime.now(datetime.timezone.utc) - checked).total_seconds()
        if age > 600:
            yield f"CephCluster {name(cluster)}: the operator last asked Ceph for its health {int(age // 60)} minutes ago", "once the operator runs", "ceph"


def recorded():
    data = json.loads(call(f"/api/v1/namespaces/{NAMESPACE}/configmaps/{BASELINE}")).get("data") or {}
    if "state" not in data:
        sys.exit("FAIL: no recorded state to compare with: run the test `record` before the change")
    state = json.loads(data["state"])
    now, bound = workloads(), volumes()
    for workload in state["ready"]:
        if not now.get(workload):
            yield f"{workload} was ready before the change and is {'not ready' if workload in now else 'gone'}", "maybe", "workload"
    for claim, volume in state["volumes"].items():
        if bound.get(claim) != ("Bound", volume):
            yield f"PersistentVolumeClaim {claim} was bound to {volume} and is {bound.get(claim, 'gone')}", "no", "volume"


def unsettled():
    """The state recorded before a change that never passed its gate must be there before another is recorded."""
    if "state" in (json.loads(call(f"/api/v1/namespaces/{NAMESPACE}/configmaps/{BASELINE}")).get("data") or {}):
        yield from recorded()


def record():
    state = {
        "ready": sorted(w for w, is_ready in workloads(applications=True).items() if is_ready),
        "volumes": {c: v for c, (phase, v) in volumes().items() if phase == "Bound"},
    }
    call(f"/api/v1/namespaces/{NAMESPACE}/configmaps/{BASELINE}", "PATCH", {"data": {"state": json.dumps(state)}})
    print(f"recorded {len(state['ready'])} ready workloads and {len(state['volumes'])} bound volumes in ConfigMap {NAMESPACE}/{BASELINE}")


def main():
    mode = sys.argv[1]
    checks = [nodes, platform, budgets, removed_apis, lost_volumes, ceph] + {"compare": [recorded], "record": [unsettled]}.get(mode, [])
    started, findings, since = time.monotonic(), [], {}
    # What is only settling (a rollout, a Pod restart) passes within the deadline.
    while True:
        try:
            findings = [finding for check in checks for finding in check()]
        except (OSError, ValueError, KeyError) as error:
            findings = [(f"the API did not answer a check: {type(error).__name__}: {error}", "maybe", "control-plane")]
        now = time.monotonic()
        waited = now - started
        # Each finding has its own time, by its section: one that comes late gets all of it, within CEPH_TIMEOUT.
        since = {section: since.get(section, now) for _, _, section in findings}
        expired = any(now - first > (CEPH_TIMEOUT if section == "ceph" else TIMEOUT) for section, first in since.items())
        # A finding nothing but a repair ends gets one minute, in case it is a restart in progress.
        if not findings or expired or waited > CEPH_TIMEOUT or (waited > 60 and all(heals == "no" for _, heals, _ in findings)):
            break
        time.sleep(10)
    if findings:
        for finding, heals, section in findings:
            print(f"FAIL: {finding}\n      heals by itself: {heals}; doc/runbooks/repair-cluster.md#{section}")
        sys.exit(1)
    print(f"{mode}: the platform is healthy ({', '.join(c.__name__ for c in checks)})")
    if mode == "record":
        record()
    if mode == "compare":
        call(f"/api/v1/namespaces/{NAMESPACE}/configmaps/{BASELINE}", "PATCH", {"data": {"state": None}})
        print("everything ready or bound before the change is again")


if __name__ == "__main__":
    main()
