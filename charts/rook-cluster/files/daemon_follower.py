"""Let an OSD and a monitor follow to the machine that replaced their node.

Rook ties both to the name of a node and does not change that when the node is
gone. An OSD waits for ever, although its disk is in the next machine of the same
worker group; a monitor is replaced by a new one only after timeouts that can add
up to half an hour. Meanwhile Rook's disruption budgets, rightly, let no further
storage node drain.

This program gives such a Deployment the name of the replacement, and nothing else. It writes
it wherever Rook will: Rook restarts an OSD whose Deployment differs from what it renders, at
any moment, also while the next storage node drains.
  - only when the old node does not exist and exactly one Ready node of the same
    MachineDeployment is free of a daemon of that kind;
  - an OSD finds its disk by its own identity, whatever the kernel calls it;
  - a monitor starts with an empty store and copies the others' data. Only one at a
    time and only while all others are in the quorum: a monitor is Ready before it
    has copied anything, and two empty ones could agree on nothing.
Deployments are never deleted, so the budgets count a daemon as down all the time.

It also keeps as many drain guards (files/drain_guard.py) as there are OSDs.

Python's standard library only. NAMESPACE, MONITOR_COUNT and DRAIN_GUARD from the environment.
"""

import datetime
import json
import os
import re
import ssl
import time
import urllib.request

ACCOUNT = "/var/run/secrets/kubernetes.io/serviceaccount"
NAMESPACE = os.environ["NAMESPACE"]
DEPLOYMENTS = f"/apis/apps/v1/namespaces/{NAMESPACE}/deployments"
# Rook's own record of the monitors' nodes, from which it renders their Deployments.
MONITORS = f"/api/v1/namespaces/{NAMESPACE}/configmaps/rook-ceph-mon-endpoints"
HOSTNAME = "kubernetes.io/hostname"
NODE_VARIABLES = ("ROOK_NODE_NAME", "ROOK_CRUSHMAP_HOSTNAME")
MONITOR_COUNT = int(os.environ["MONITOR_COUNT"])
DRAIN_GUARD = os.environ["DRAIN_GUARD"]


def call(path, method="GET", body=None):
    with open(f"{ACCOUNT}/token", encoding="ascii") as token:
        headers = {"Authorization": f"Bearer {token.read()}", "Content-Type": "application/strategic-merge-patch+json"}
    request = urllib.request.Request("https://kubernetes.default.svc" + path, method=method, headers=headers,
                                     data=None if body is None else json.dumps(body).encode())
    with urllib.request.urlopen(request, timeout=20, context=ssl.create_default_context(cafile=f"{ACCOUNT}/ca.crt")) as response:
        return json.load(response)


def group(node):
    """Cluster API names a machine <MachineDeployment>-<template hash>-<random>."""
    return node.rsplit("-", 2)[0]


def ready(node):
    return not node["spec"].get("unschedulable") and any(
        c["type"] == "Ready" and c["status"] == "True" for c in node["status"].get("conditions", []))


def record_monitor(monitor, node):
    record = call(MONITORS)
    mapping = json.loads(record["data"]["mapping"])
    address = next(a["address"] for a in node["status"]["addresses"] if a["type"] == "InternalIP")
    name = node["metadata"]["name"]
    mapping["node"][monitor] = {"Name": name, "Hostname": name, "Address": address}
    # With the version read above: refused when Rook has written in between.
    call(MONITORS, "PATCH", {"metadata": {"resourceVersion": record["metadata"]["resourceVersion"]}, "data": {"mapping": json.dumps(mapping)}})


def quorum():
    """The monitors in the quorum, when one is missing and Ceph said so in the last three
    minutes; Rook asks every minute, and gets no answer without a quorum."""
    for cluster in call(f"/apis/ceph.rook.io/v1/namespaces/{NAMESPACE}/cephclusters")["items"]:
        state = cluster.get("status", {}).get("ceph", {})
        checked = datetime.datetime.fromisoformat(state.get("lastChecked", "1970-01-01T00:00:00Z"))
        found = re.search(r"quorum ([a-z,]+)", state.get("details", {}).get("MON_DOWN", {}).get("message", ""))
        if found and datetime.datetime.now(datetime.timezone.utc) - checked < datetime.timedelta(minutes=3):
            return set(found.group(1).split(","))
    return set()


def moved(template, old, new):
    """The change of a Pod template that Rook makes for a daemon on another node. The labels and the
    argument with its place in the CRUSH map keep the first name there, and so does Rook."""
    change = {"spec": {"nodeSelector": {HOSTNAME: new}}}
    if template.get("metadata", {}).get("labels", {}).get("failure-domain") == old:
        change["metadata"] = {"labels": {"failure-domain": new}}
    containers = []
    for container in template["spec"].get("containers", []):
        env = [{"name": e["name"], "value": new} for e in container.get("env", []) if e["name"] in NODE_VARIABLES and e.get("value") == old]
        if env:
            containers.append({"name": container["name"], "env": env})
    if containers:
        change["spec"]["containers"] = containers
    return change


def follow(app, nodes):
    daemons = call(f"{DEPLOYMENTS}?labelSelector=app%3D{app}")["items"]
    places = {d["metadata"]["name"]: d["spec"]["template"]["spec"].get("nodeSelector", {}).get(HOSTNAME) for d in daemons}
    up = {d["metadata"]["name"] for d in daemons if d.get("status", {}).get("readyReplicas", 0) > 0}
    for daemon in daemons:
        name = daemon["metadata"]["name"]
        old = places[name]
        if not old or old in nodes:
            continue
        free = [n for n, node in nodes.items() if group(n) == group(old) and ready(node) and n not in places.values()]
        if len(free) != 1:
            print(f"{name}: its node {old} is gone; free Ready nodes of its group: {free or 'none yet'}", flush=True)
            continue
        if app == "rook-ceph-mon":
            # A fourth one: Rook is replacing it already.
            others = {d["metadata"]["labels"]["mon"] for d in daemons if d["metadata"]["name"] != name}
            if len(daemons) != MONITOR_COUNT or len(up - {name}) != MONITOR_COUNT - 1 or not others <= quorum():
                print(f"{name}: its node {old} is gone; left to Rook, or until the other monitors are in the quorum", flush=True)
                continue
            record_monitor(daemon["metadata"]["labels"]["mon"], nodes[free[0]])
        call(f"{DEPLOYMENTS}/{name}", "PATCH", {"spec": {"template": moved(daemon["spec"]["template"], old, free[0])}})
        places[name] = free[0]
        print(f"{name}: from {old} to {free[0]}", flush=True)


def guard():
    osds = len(call(f"{DEPLOYMENTS}?labelSelector=app%3Drook-ceph-osd")["items"])
    # Before the first OSD there is one, which waits for it.
    if call(f"{DEPLOYMENTS}/{DRAIN_GUARD}")["spec"]["replicas"] != max(osds, 1):
        call(f"{DEPLOYMENTS}/{DRAIN_GUARD}", "PATCH", {"spec": {"replicas": max(osds, 1)}})
        print(f"{DRAIN_GUARD}: one for each of {osds} OSDs", flush=True)


def main():
    while True:
        try:
            existing = {n["metadata"]["name"]: n for n in call("/api/v1/nodes")["items"]}
            for kind in ("rook-ceph-osd", "rook-ceph-mon"):
                follow(kind, existing)
            guard()
        except (OSError, KeyError, ValueError, StopIteration) as error:
            print(f"will try again: {type(error).__name__}: {error}", flush=True)
        time.sleep(15)


if __name__ == "__main__":
    main()
