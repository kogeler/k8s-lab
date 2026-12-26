#!/usr/bin/env python3
"""The mandatory gate around a change of a cluster's version or node templates.

    cluster_upgrade.py before     nothing has changed yet: may it?
    cluster_upgrade.py after      everything has converged and works as before
    cluster_upgrade.py converged  Cluster API has converged (a change of counts)
    cluster_upgrade.py fits       the node pool has room for the cluster as it is wanted
    cluster_upgrade.py attempt    the same, and for Terraform: a new number while --change is not on the Cluster yet

One implementation for both owners: Terraform's module workload_cluster runs it
around its two releases, role management_cluster around those of mgmt-1. There
is no switch that skips it. A cluster that fails is repaired first
(doc/runbooks/repair-cluster.md).

Needs python3, kubectl, helm and openssl on the machine that runs it.
"""

import argparse
import base64
import contextlib
import datetime
import gzip
import hashlib
import http.client
import json
import os
import pathlib
import re
import ssl
import subprocess
import sys
import tempfile
import time
import urllib.request

IMAGES = "https://images.linuxcontainers.org/capn/streams/v1/images.json"
RUNBOOK = "doc/runbooks/repair-cluster.md"
# The releases with a gate, in the order they build on each other.
GATES = ["cni-calico-config", "cni-cilium", "cni-gate", "metallb-config", "rook-cluster"]
CNI_RELEASE = {"calico": "cni-calico-config", "cilium": "cni-cilium"}
# Rook starts its work on the OSDs again after 20 minutes without progress, as when
# a node went in the middle of it; Gate C's own deadline is 50 minutes.
GATE_TIMEOUT = {"rook-cluster": "60m"}
DOCTOR = "cluster-doctor"
# Longer than its own deadline (charts/cluster-doctor).
DOCTOR_TIMEOUT = "25m"
API_NAME = "kubernetes.default.svc"
CONTROL_PLANES = "kubeadmcontrolplanes.controlplane.cluster.x-k8s.io"
GROUPS = "machinedeployments.cluster.x-k8s.io"


class Refused(Exception):
    """The cluster may not be changed, or did not come through the change."""


def say(text):
    print(f"==> {text}", flush=True)


# An API server that is being replaced: mgmt-1 has one, and it answers again.
TRANSIENT = re.compile(r"connection re|refused|timed? ?out|\bEOF\b|TLS handshake|no route|unable to connect|etcdserver|unavailable"
                       r"|not currently able|http2:|InternalError|unexpected error", re.I)


def run(*command, check=True):
    for _ in range(20):
        result = subprocess.run(command, capture_output=True, text=True)
        if not check or result.returncode == 0 or not TRANSIENT.search(result.stderr):
            break
        time.sleep(6)
    if check and result.returncode:
        raise Refused(f"{' '.join(command[:1] + command[3:7])}: {result.stderr.strip() or result.stdout.strip()}")
    return result


class Api:
    """One cluster, through kubectl and helm with its kubeconfig."""

    def __init__(self, kubeconfig):
        self.kubeconfig = kubeconfig

    def kubectl(self, *arguments, check=True):
        return run("kubectl", "--kubeconfig", self.kubeconfig, "--request-timeout=30s", *arguments, check=check)

    def get(self, *arguments):
        """The object or list as a dict; None when the object does not exist. kubectl prints nothing for an empty list too."""
        out = self.kubectl("get", *arguments, "--ignore-not-found", "-o", "json").stdout
        if out.strip():
            return json.loads(out)
        named = len(arguments) > 1 and not arguments[1].startswith("-")
        return None if named else {"items": []}

    def releases(self):
        out = run("helm", "--kubeconfig", self.kubeconfig, "list", "--all-namespaces", "-o", "json").stdout
        return {release["name"]: release for release in json.loads(out)}

    def test(self, release, namespace, timeout, only=None):
        command = ["helm", "--kubeconfig", self.kubeconfig, "test", release, "--namespace", namespace, "--timeout", timeout, "--logs"]
        if only:
            command += ["--filter", f"name={only}"]
        result = subprocess.run(command, capture_output=True, text=True)
        return result.returncode == 0, "\n".join(
            line for line in (result.stdout + result.stderr).splitlines() if line.strip() and not re.match(r"[A-Z ]+: ", line) or "FAIL" in line or "Error" in line)


def minor(version):
    major, second = re.match(r"v?(\d+)\.(\d+)", version).groups()
    return int(major), int(second)


def seconds(duration):
    """A Go duration of h, m and s."""
    return sum(int(value) * {"h": 3600, "m": 60, "s": 1}[unit] for value, unit in re.findall(r"(\d+)([hms])", duration))


def number(version):
    return tuple(int(part) for part in re.match(r"v?(\d+)\.(\d+)\.(\d+)", version).groups())


def satisfies(version, constraint):
    """`version` against a Chart.yaml kubeVersion: comparators joined by spaces or commas."""
    if not re.fullmatch(r"((>=|<=|>|<|=)\s*v?\d+(\.\d+){0,2}(-[0-9A-Za-z.-]+)?[\s,]*)+", constraint.strip()):
        raise Refused(f"kubeVersion {constraint!r} is not understood: comparators joined by spaces or commas")
    wanted = number(version)
    for operator, bound in re.findall(r"(>=|<=|>|<|=)\s*v?([0-9.]+)", constraint):
        limit = tuple(int(part) for part in (bound.split(".") + ["0", "0"])[:3])
        if not {">=": wanted >= limit, "<=": wanted <= limit, ">": wanted > limit, "<": wanted < limit, "=": wanted == limit}[operator]:
            return False
    return True


@contextlib.contextmanager
def private_directory():
    # mkdtemp: 0700; everything in it is gone when the command ends.
    with tempfile.TemporaryDirectory(prefix="k8s-lab-") as path:
        yield pathlib.Path(path)


def write_private(path, content):
    with os.fdopen(os.open(path, os.O_CREAT | os.O_WRONLY | os.O_TRUNC, 0o600), "wb") as handle:
        handle.write(content)


class Cluster:
    def __init__(self, options, scratch):
        self.name, self.namespace = options.cluster, options.namespace
        self.mgmt, self.scratch, self.options = Api(options.mgmt_kubeconfig), scratch, options
        self.object = self.mgmt.get("clusters.cluster.x-k8s.io", self.name, "-n", self.namespace)
        self._api = None

    @property
    def api(self):
        """The cluster's own API, at the address the LXD host publishes it on."""
        if self._api is None:
            secret = self.mgmt.get("secret", f"{self.name}-kubeconfig", "-n", self.namespace)
            port = self.object["metadata"].get("annotations", {}).get("k8s-lab.io/api-proxy-port")
            if secret is None or port is None:
                raise Refused(f"cluster {self.name} has no kubeconfig Secret or no published API port")
            path = self.scratch / "kubeconfig"
            write_private(path, base64.b64decode(secret["data"]["value"]))
            entry = run("kubectl", "--kubeconfig", str(path), "config", "view", "-o", "jsonpath={.clusters[0].name}").stdout
            run("kubectl", "--kubeconfig", str(path), "config", "set-cluster", entry,
                f"--server=https://{self.options.api_host}:{port}", f"--tls-server-name={API_NAME}")
            self._api = Api(str(path))
            for attempt in range(6):
                answer = self._api.kubectl("get", "--raw", "/readyz", check=False)
                if answer.returncode == 0:
                    break
                time.sleep(10)
            else:
                self._api = None
                raise Refused(f"the API of {self.name} does not answer or has no etcd quorum: {answer.stderr.strip()} ({RUNBOOK}#control-plane)")
        return self._api

    def annotation(self, name, default=None):
        return ((self.object or {}).get("metadata", {}).get("annotations") or {}).get(f"k8s-lab.io/{name}", default)

    def owned(self, kind):
        """The cluster's objects of a kind on the management cluster."""
        return self.mgmt.get(kind, "-n", self.namespace, "-l", f"cluster.x-k8s.io/cluster-name={self.name}")["items"]

    def addons(self):
        """The add-on releases; empty before the add-on root was applied for the first time."""
        releases = self.api.releases()
        broken = [f"{r['name']} is {r['status']}" for r in releases.values() if r["status"].startswith("pending")]
        if broken:
            raise Refused(f"a Helm operation was interrupted: {', '.join(broken)} ({RUNBOOK}#pending-release)")
        return releases

    def converge(self, timeout):
        # The control plane that answers helm may be the one being replaced: a
        # lost connection is no verdict, the test starts again.
        deadline = time.monotonic() + seconds(timeout)
        while True:
            passed, output = self.mgmt.test(self.name, self.namespace, f"{max(30, int(deadline - time.monotonic()))}s")
            if passed or time.monotonic() > deadline or not TRANSIENT.search(output):
                return passed, output
            time.sleep(10)

    def doctor(self, mode):
        releases = self.addons()
        if DOCTOR not in releases:
            raise Refused(f"{self.name} has add-ons but no {DOCTOR}: apply its add-on root (mgmt-1: run the playbook) first")
        say(f"{DOCTOR}: {mode}")
        passed, output = self.api.test(DOCTOR, releases[DOCTOR]["namespace"], DOCTOR_TIMEOUT, f"{DOCTOR}-{mode}")
        print(output, flush=True)
        if not passed:
            raise Refused(f"the platform of {self.name} is not healthy: repair it first ({RUNBOOK})")

    def gates(self):
        releases = self.addons()
        missing = [name for name in (CNI_RELEASE[self.annotation("cni", "calico")], "cni-gate", "metallb-config") if name not in releases]
        if missing:
            raise Refused(f"{self.name} has no release {', '.join(missing)}: apply its add-on root (mgmt-1: run the playbook) first")
        for gate in GATES:
            if gate not in releases:
                continue
            say(f"the gate of {gate}")
            passed, output = self.api.test(gate, releases[gate]["namespace"], GATE_TIMEOUT.get(gate, self.options.test_timeout))
            if not passed:
                raise Refused(f"the gate of {gate} failed on {self.name}: {output}")

    # ---- before -----------------------------------------------------------------

    def target_allowed(self, live, target):
        if number(target) < number(live):
            raise Refused(f"{live} → {target}: Kubernetes cannot be downgraded")
        if minor(target)[0] != minor(live)[0] or minor(target)[1] - minor(live)[1] > 1:
            raise Refused(f"{live} → {target}: one minor version at a time")
        if self.options.custom_image:
            say(f"the node image is not CAPN's: whether it exists for {target} is not checked")
        else:
            image_exists(target, self.options.node_type)
        for release in self.addons().values():
            constraint = chart_kube_version(self.api, release)
            if constraint and not satisfies(target, constraint):
                raise Refused(f"add-on {release['name']} supports Kubernetes {constraint}, not {target}: upgrade the add-on first")

    def unfinished(self):
        """Why the last change of the templates has not come to its end; empty when it has."""
        if pending := self.templates_applied():
            return pending
        rolling = [f"{item['kind']} {item['metadata']['name']} is rolling out"
                   for item in self.owned(CONTROL_PLANES) + self.owned(GROUPS)
                   if any(c["type"] == "RollingOut" and c["status"] == "True" for c in item.get("status", {}).get("conditions", []))]
        joining = [f"machine {m['metadata']['name']} never became a node" for m in self.owned("machines.cluster.x-k8s.io") if not m.get("status", {}).get("nodeRef")]
        return ", ".join(rolling + joining)

    def ceph_clusters(self):
        if self.api.get("customresourcedefinition", "cephclusters.ceph.rook.io") is None:
            return []
        return self.api.get("cephclusters.ceph.rook.io", "-A")["items"]

    def repairable(self):
        """A template may be corrected while its rollout is stuck, never the version changed."""
        self.api.kubectl("get", "--raw", "/readyz/etcd")
        for ceph in self.ceph_clusters():
            health = ceph.get("status", {}).get("ceph", {}).get("health", "unknown")
            if health not in ("HEALTH_OK", "HEALTH_WARN"):
                raise Refused(f"Ceph is {health}: no node may be replaced ({RUNBOOK}#ceph)")

    def snapshot(self, live, target):
        stamp = datetime.datetime.now(datetime.timezone.utc).strftime("%Y%m%dT%H%M%SZ")
        directory = pathlib.Path(self.options.backup_dir) / self.name / f"{stamp}-{live}-{target}"
        directory.mkdir(parents=True, mode=0o700)
        size = etcd_snapshot(self, directory / "etcd.db")
        say(f"etcd snapshot: {directory}/etcd.db ({size // 1024 // 1024} MiB, checksum verified)")

    def network_free(self):
        """One cluster per internal network, for the cluster's whole life: the networks isolate the clusters."""
        network = self.options.network
        live = self.annotation("network", network)
        if live != network:
            raise Refused(f"{self.name} is on network {live}; a live cluster cannot move to {network}: create another cluster there")
        for other in self.mgmt.get("clusters.cluster.x-k8s.io", "-A")["items"]:
            meta = other["metadata"]
            if (meta["namespace"], meta["name"]) != (self.namespace, self.name) and (meta.get("annotations") or {}).get("k8s-lab.io/network") == network:
                raise Refused(f"network {network} belongs to cluster {meta['namespace']}/{meta['name']}: "
                              "every cluster has a network of its own (k8s_lab_cluster_networks)")

    def fits(self):
        """The root disks of all clusters, with the nodes a rolling update adds, fit into the node pool
        at its largest: so it never fills up, whatever the nodes write."""
        wanted, room = self.options.disk_gib, self.options.node_disks_gib
        if wanted <= int(self.annotation("disk-gib", 0)):
            return
        others = {c["metadata"]["name"]: int((c["metadata"].get("annotations") or {}).get("k8s-lab.io/disk-gib", 0))
                  for c in self.mgmt.get("clusters.cluster.x-k8s.io", "-A")["items"]
                  if (c["metadata"]["namespace"], c["metadata"]["name"]) != (self.namespace, self.name)}
        if wanted + sum(others.values()) > room:
            taken = ", ".join(f"{name} {size}" for name, size in sorted(others.items())) or "nothing else"
            raise Refused(f"the disks of {self.name} take up to {wanted} GiB, a rolling update included; the node pool has {room} GiB for all clusters, of which "
                          f"others have {sum(others.values())} ({taken}): smaller or fewer disks, or a larger lxd_pool.max_size_gib on the host")

    def unchangeable(self):
        """What a cluster is created with and keeps: a rollout would break it half-way."""
        network = self.object["spec"]["clusterNetwork"]
        for what, live, wanted in (
                ("node_type", self.annotation("node-type", "container"), self.options.node_type),
                ("cni", self.annotation("cni", "calico"), self.options.cni),
                ("pod_cidrs", ",".join(network["pods"]["cidrBlocks"]), self.options.pod_cidrs),
                ("service_cidrs", ",".join(network["services"]["cidrBlocks"]), self.options.service_cidrs)):
            if live != wanted:
                raise Refused(f"{what} of {self.name} is {live}; a live cluster cannot change to {wanted}: create another cluster")

    def groups_to_remove(self):
        """The worker groups the change takes away, when that is safe."""
        wanted = set(self.options.worker_groups.split(","))
        live = {g["name"] for g in self.object["spec"]["topology"].get("workers", {}).get("machineDeployments", [])}
        removed = live - wanted
        if removed and wanted - live:
            raise Refused(f"worker groups {', '.join(sorted(removed))} go and {', '.join(sorted(wanted - live))} come in one change: "
                          "add the new ones first, remove the old ones in a second apply")
        if removed and self.addons() and self.ceph_clusters():
            osds = {d["spec"]["template"]["spec"].get("nodeSelector", {}).get("kubernetes.io/hostname")
                    for d in self.api.get("deployments", "-A", "-l", "app=rook-ceph-osd")["items"]}
            for node in self.api.get("nodes")["items"]:
                group = node["metadata"]["labels"].get("node.cluster.x-k8s.io/group")
                if group in removed and node["metadata"]["name"] in osds:
                    raise Refused(f"worker group {group} holds an OSD of Ceph: take it out of Ceph first (doc/runbooks/ceph.md)")
        return removed

    def remove_groups(self, removed):
        # Cluster API lets no class go that a Cluster names, and the class release
        # comes before the Cluster's: the Cluster lets go of the group here.
        if removed:
            say(f"worker groups leave the cluster: {', '.join(sorted(removed))}")
            kept = [g for g in self.object["spec"]["topology"]["workers"]["machineDeployments"] if g["name"] not in removed]
            self.mgmt.kubectl("patch", "clusters.cluster.x-k8s.io", self.name, "-n", self.namespace, "--type=merge",
                              "-p", json.dumps({"spec": {"topology": {"workers": {"machineDeployments": kept}}}}))

    def before(self):
        self.network_free()
        self.fits()
        target = self.options.target_version
        if self.object is None:
            if not self.options.custom_image:
                image_exists(target, self.options.node_type)
            say(f"{self.name} does not exist yet: nothing to check")
            return
        live = self.object["spec"]["topology"]["version"]
        self.unchangeable()
        removed = self.groups_to_remove()
        change = f"{live} → {target}" if live != target else f"new node templates on {live}"
        say(f"{self.name}: {change}")
        if live != target:
            self.target_allowed(live, target)
        if not self.addons():
            say(f"no add-on is installed on {self.name} yet (apply its add-on root): only etcd is saved")
            self.snapshot(live, target)
            self.remove_groups(removed)
            return
        converged, output = self.converge("3m")
        if not converged:
            if live != target:
                raise Refused(f"{self.name} has not converged, a new version may not start: {output} ({RUNBOOK}#stuck-rollout)")
            if not (unfinished := self.unfinished()):
                raise Refused(f"{self.name} has not converged, although no rollout is under way: {output} ({RUNBOOK})")
            self.repairable()
            say(f"the last rollout has not finished ({unfinished}): its templates may be corrected; the state recorded before it stays")
            self.snapshot(live, target)
            self.remove_groups(removed)
            return
        self.doctor("record")
        self.gates()
        self.snapshot(live, target)
        self.remove_groups(removed)

    # ---- after ------------------------------------------------------------------

    def templates_applied(self):
        """Why the new templates have not reached the control plane and every group yet; empty when they have."""
        def get(kind, name):
            return self.mgmt.get(kind, name, "-n", self.namespace)

        def source(item):
            return ((item or {}).get("metadata", {}).get("annotations") or {}).get("cluster.x-k8s.io/cloned-from-name")

        machine, config = "lxcmachinetemplates.infrastructure.cluster.x-k8s.io", "kubeadmconfigtemplates.bootstrap.cluster.x-k8s.io"
        spec = get("clusterclasses.cluster.x-k8s.io", self.object["spec"]["topology"]["classRef"]["name"])["spec"]
        planes, groups = self.owned(CONTROL_PLANES), self.owned(GROUPS)
        pairs = []
        for plane in planes:
            pairs.append((source(plane), spec["controlPlane"]["templateRef"]["name"]))
            pairs.append((source(get(machine, plane["spec"]["machineTemplate"]["spec"]["infrastructureRef"]["name"])),
                          spec["controlPlane"]["machineInfrastructure"]["templateRef"]["name"]))
        classes = {c["class"]: c for c in spec["workers"]["machineDeployments"]}
        for wanted in self.object["spec"]["topology"].get("workers", {}).get("machineDeployments", []):
            live = [g for g in groups if g["metadata"]["labels"].get("topology.cluster.x-k8s.io/deployment-name") == wanted["name"]]
            if not live:
                return f"worker group {wanted['name']} does not exist yet"
            template = live[0]["spec"]["template"]["spec"]
            pairs.append((source(get(machine, template["infrastructureRef"]["name"])), classes[wanted["class"]]["infrastructure"]["templateRef"]["name"]))
            pairs.append((source(get(config, template["bootstrap"]["configRef"]["name"])), classes[wanted["class"]]["bootstrap"]["templateRef"]["name"]))
        if not planes:
            return "no control plane yet"
        return ", ".join(f"{live} instead of {want}" for live, want in pairs if live != want)

    def wait_converged(self):
        if self.object is None:
            raise Refused(f"cluster {self.name} does not exist")
        say("the current node templates reach the control plane and every worker group")
        deadline = time.monotonic() + 300
        while pending := self.templates_applied():
            if time.monotonic() > deadline:
                raise Refused(f"the topology controller has not taken over the templates within 300 s: {pending} ({RUNBOOK}#stuck-rollout)")
            time.sleep(5)
        if not self.addons():
            say(f"no add-on is installed on {self.name} yet: apply its add-on root, whose gates finish the check")
            return False
        say(f"Cluster API converges (up to {self.options.converge_timeout})")
        converged, output = self.converge(self.options.converge_timeout)
        if not converged:
            raise Refused(f"{self.name} has not converged within {self.options.converge_timeout}: {output} ({RUNBOOK}#stuck-rollout)")
        return True

    def machines_replaced(self):
        target = self.options.target_version
        machines = self.owned("machines.cluster.x-k8s.io")
        # CAPN lets go of one only when its LXD instance is deleted.
        instances = self.owned("lxcmachines.infrastructure.cluster.x-k8s.io")
        nodes = self.api.get("nodes")["items"]
        wrong = [m["metadata"]["name"] for m in machines if m["spec"].get("version") != target or m["metadata"].get("deletionTimestamp")]
        wrong += [n["metadata"]["name"] for n in nodes if n["status"]["nodeInfo"]["kubeletVersion"] != target]
        if len(instances) != len(machines) or len(nodes) != len(machines):
            wrong.append(f"{len(machines)} Machines, {len(instances)} LXD instances, {len(nodes)} nodes")
        return wrong

    def after(self):
        if not self.wait_converged():
            return
        # An old machine's instance goes a moment after its replacement is ready.
        for _ in range(30):
            if not (wrong := self.machines_replaced()):
                break
            time.sleep(10)
        else:
            raise Refused(f"not on {self.options.target_version}, or left over: {', '.join(wrong)}")
        namespace = self.addons().get(DOCTOR, {}).get("namespace", DOCTOR)
        state = self.api.get("configmap", f"{DOCTOR}-baseline", "-n", namespace)
        self.doctor("compare" if ((state or {}).get("data") or {}).get("state") else "check")
        self.gates()
        say(f"{self.name} runs {self.options.target_version}; everything recorded before the change is there")

    def converged(self):
        self.wait_converged()

    def attempt(self):
        """Terraform remembers a gate that passed, even when the apply broke off before it
        changed anything. The Cluster carries --change and the number of the attempt
        that brought it there; until then every plan gets a new number, and with it the
        gate again. As every plan passes here, it is also where a cluster is refused
        that the node pool has no room for, a change of counts included."""
        self.fits()
        change, _, number_ = self.annotation("gate", "").partition(".")
        print(json.dumps({"attempt": number_ if change == self.options.change else datetime.datetime.now(datetime.timezone.utc).strftime("%Y%m%dT%H%M%S%fZ")}))


def image_exists(version, node_type):
    try:
        with urllib.request.urlopen(IMAGES, timeout=60) as response:
            products = json.load(response)["products"].values()
    except OSError as error:
        raise Refused(f"CAPN's image server does not answer ({error}): a rollout could not fetch the image either") from None
    files = {name for product in products if product["arch"] == "amd64" and f"kubeadm/{version}" in product["aliases"].split(",")
             for release in product["versions"].values() for name in release["items"]}
    wanted = {"disk1.img", "disk-kvm.img"} if node_type == "virtual-machine" else {"lxd_combined.tar.gz", "incus_combined.tar.gz"}
    if not files & wanted:
        raise Refused(f"CAPN's image server has no {node_type} image kubeadm/{version} for amd64")


def chart_kube_version(api, release):
    """kubeVersion of the installed chart, from Helm's release record."""
    record = api.get("secret", f"sh.helm.release.v1.{release['name']}.v{release['revision']}", "-n", release["namespace"])
    if record is None:
        return ""
    content = json.loads(gzip.decompress(base64.b64decode(base64.b64decode(record["data"]["release"]))))
    return content["chart"]["metadata"].get("kubeVersion", "")


def etcd_snapshot(cluster, destination):
    """etcd's own snapshot stream through a port-forward to a member; returns its size.

    A client certificate for the one connection is issued from the etcd CA that
    Cluster API keeps on the management cluster.
    """
    secret = cluster.mgmt.get("secret", f"{cluster.name}-etcd", "-n", cluster.namespace)
    ca, key, client, client_key, request, extension = (cluster.scratch / f"etcd-{n}" for n in ("ca.crt", "ca.key", "client.crt", "client.key", "client.csr", "ext"))
    write_private(ca, base64.b64decode(secret["data"]["tls.crt"]))
    write_private(key, base64.b64decode(secret["data"]["tls.key"]))
    write_private(extension, b"extendedKeyUsage=clientAuth\n")
    write_private(client_key, b"")
    run("openssl", "req", "-new", "-newkey", "rsa:2048", "-nodes", "-subj", "/O=k8s-lab/CN=k8s-lab-snapshot", "-keyout", str(client_key), "-out", str(request))
    run("openssl", "x509", "-req", "-in", str(request), "-CA", str(ca), "-CAkey", str(key), "-set_serial", "1", "-days", "1",
        "-extfile", str(extension), "-out", str(client))
    pods = cluster.api.get("pods", "-n", "kube-system", "-l", "component=etcd")["items"]
    ready = [p["metadata"]["name"] for p in pods if any(c["type"] == "Ready" and c["status"] == "True" for c in p["status"].get("conditions", []))]
    if not ready:
        raise Refused(f"no etcd member of {cluster.name} is Ready ({RUNBOOK}#control-plane)")
    forward = subprocess.Popen(["kubectl", "--kubeconfig", cluster.api.kubeconfig, "-n", "kube-system", "port-forward", f"pod/{ready[0]}", ":2379"],
                               stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    partial = destination.with_suffix(".part")
    try:
        ready_line = re.search(r":(\d+) ->", forward.stdout.readline())
        if ready_line is None:
            raise Refused(f"no connection to the etcd member {ready[0]}")
        port = int(ready_line.group(1))
        # The member's certificate names the node; the CA is the cluster's own.
        tls = ssl.create_default_context(cafile=str(ca))
        tls.check_hostname = False
        tls.load_cert_chain(str(client), str(client_key))
        connection = http.client.HTTPSConnection("127.0.0.1", port, context=tls, timeout=120)
        connection.request("POST", "/v3/maintenance/snapshot", body="{}", headers={"Content-Type": "application/json"})
        response = connection.getresponse()
        if response.status != 200:
            raise Refused(f"etcd answered the snapshot request with {response.status}")
        # etcd appends the SHA-256 of the database: hold back the last 32 bytes.
        digest, held, size = hashlib.sha256(), b"", 0
        with os.fdopen(os.open(partial, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600), "wb") as out:
            for line in response:
                message = json.loads(line)
                if "error" in message:
                    raise Refused(f"etcd stopped the snapshot: {message['error'].get('message')}")
                blob = base64.b64decode(message["result"].get("blob", ""))
                out.write(blob)
                size, held = size + len(blob), held + blob
                digest.update(held[:-32])
                held = held[-32:]
        if size <= 32 or digest.digest() != held:
            raise Refused("the etcd snapshot is damaged: its checksum does not match")
        partial.rename(destination)
        return size
    except (OSError, http.client.HTTPException) as error:
        raise Refused(f"the etcd snapshot broke off: {error}") from None
    finally:
        partial.unlink(missing_ok=True)
        forward.terminate()
        forward.wait()


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("stage", choices=["before", "after", "converged", "fits", "attempt"])
    parser.add_argument("--cluster", required=True)
    parser.add_argument("--namespace", required=True, help="of the Cluster on the management cluster")
    parser.add_argument("--mgmt-kubeconfig", required=True)
    parser.add_argument("--api-host", required=True, help="address the runner reaches the LXD host at")
    parser.add_argument("--target-version", required=True)
    parser.add_argument("--node-type", choices=["container", "virtual-machine"], default="container")
    parser.add_argument("--cni", choices=["calico", "cilium"], default="calico")
    parser.add_argument("--pod-cidrs", required=True, help="IPv4,IPv6")
    parser.add_argument("--service-cidrs", required=True, help="IPv4,IPv6")
    parser.add_argument("--worker-groups", required=True, help="names, joined by commas")
    parser.add_argument("--change", default="", help="attempt: a digest of everything the gate guards")
    parser.add_argument("--network", required=True, help="the cluster's internal LXD network")
    parser.add_argument("--disk-gib", type=int, required=True, help="root disks of the cluster's instances, with those a rolling update adds")
    parser.add_argument("--node-disks-gib", type=int, required=True, help="what the node pool has for all clusters")
    parser.add_argument("--custom-image", action="store_true", help="the nodes use an image that is not CAPN's")
    parser.add_argument("--backup-dir", required=True, help="etcd snapshots go to <dir>/<cluster>/")
    parser.add_argument("--converge-timeout", default="45m")
    parser.add_argument("--test-timeout", default="15m")
    options = parser.parse_args()
    os.umask(0o077)
    try:
        with private_directory() as scratch:
            getattr(Cluster(options, scratch), options.stage)()
    except Refused as error:
        sys.exit(f"FAIL: {error}")


if __name__ == "__main__":
    main()
