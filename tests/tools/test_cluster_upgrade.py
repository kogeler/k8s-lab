"""What tools/cluster_upgrade.py decides, without a cluster."""

import argparse
import importlib.util
import pathlib
import unittest
from unittest import mock

ROOT = pathlib.Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("cluster_upgrade", ROOT / "tools/cluster_upgrade.py")
tool = importlib.util.module_from_spec(spec)
spec.loader.exec_module(tool)

PODS, SERVICES = "10.244.0.0/16,fd42:1::/56", "10.96.0.0/16,fd42:2::/112"
VERSION = "v1.36.4"


def options(**changes):
    values = {"cluster": "one", "namespace": "ns", "mgmt_kubeconfig": "/none", "api_host": "192.0.2.1", "target_version": VERSION,
              "node_type": "container", "cni": "calico", "network": "net", "pod_cidrs": PODS, "service_cidrs": SERVICES,
              "worker_groups": "default", "change": "", "disk_gib": 80, "node_disks_gib": 280, "custom_image": False, "backup_dir": "/none", "converge_timeout": "45m", "test_timeout": "15m"}
    return argparse.Namespace(**values | changes)


def cluster_object(**annotations):
    return {"metadata": {"name": "one", "namespace": "ns", "annotations": {
                "k8s-lab.io/network": "net", "k8s-lab.io/node-type": "container", "k8s-lab.io/cni": "calico", **annotations}},
            "spec": {"clusterNetwork": {"pods": {"cidrBlocks": PODS.split(",")}, "services": {"cidrBlocks": SERVICES.split(",")}},
                     "topology": {"version": VERSION, "classRef": {"name": "one"},
                                  "workers": {"machineDeployments": [{"name": "default", "class": "default", "replicas": 2}]}}}}


class FakeCluster(tool.Cluster):
    """A healthy, converged cluster; `calls` records what the gate did."""

    api = mock.Mock()

    def __init__(self, live, **changes):
        self.object, self.options, self.calls = live, options(**changes), []
        self.name, self.namespace, self.mgmt = "one", "ns", mock.Mock()
        self.mgmt.get.return_value = {"items": []}
        self.api = mock.Mock()
        self.releases, self.has_converged, self.reason, self.health = {"cluster-doctor": {}}, True, "", None

    def addons(self):
        return self.releases

    def converge(self, timeout):
        return self.has_converged, "not yet"

    def unfinished(self):
        return self.reason

    def ceph_clusters(self):
        return [{"status": {"ceph": {"health": self.health}}}] if self.health else []

    def doctor(self, mode):
        self.calls.append(mode)

    def gates(self):
        self.calls.append("gates")

    def snapshot(self, live, target):
        self.calls.append("snapshot")


class Get(unittest.TestCase):
    """kubectl prints nothing for an object that is not there and for a list without items."""

    def test_nothing_printed(self):
        api = tool.Api("/none")
        with mock.patch.object(tool, "run", return_value=mock.Mock(stdout="")):
            self.assertIsNone(api.get("secret", "name", "-n", "ns"))
            for arguments in (["nodes"], ["clusters", "-A"], ["machines", "-n", "ns", "-l", "a=b"]):
                self.assertEqual(api.get(*arguments), {"items": []})


class Before(unittest.TestCase):
    def refused(self, cluster, reason):
        with self.assertRaisesRegex(tool.Refused, reason):
            cluster.before()
        self.assertNotIn("snapshot", cluster.calls)
        cluster.mgmt.kubectl.assert_not_called()

    def test_a_healthy_cluster_is_checked_and_saved(self):
        cluster = FakeCluster(cluster_object())
        cluster.before()
        self.assertEqual(cluster.calls, ["record", "gates", "snapshot"])

    def test_what_a_live_cluster_keeps(self):
        for change, reason in (({"node_type": "virtual-machine"}, "node_type"), ({"cni": "cilium"}, "cni"), ({"network": "other"}, "cannot move"),
                               ({"pod_cidrs": "10.1.0.0/16,fd42:9::/56"}, "pod_cidrs"), ({"service_cidrs": "10.1.0.0/16,fd42:9::/112"}, "service_cidrs")):
            with self.subTest(change):
                self.refused(FakeCluster(cluster_object(), **change), reason)

    def test_not_converged_and_nothing_rolling_is_refused(self):
        cluster = FakeCluster(cluster_object())
        cluster.has_converged = False
        self.refused(cluster, "no rollout is under way")

    def test_a_stuck_rollout_may_be_corrected(self):
        cluster = FakeCluster(cluster_object())
        cluster.has_converged, cluster.reason, cluster.health = False, "MachineDeployment is rolling out", "HEALTH_WARN"
        cluster.before()
        self.assertEqual(cluster.calls, ["snapshot"])

    def test_a_stuck_rollout_waits_for_ceph(self):
        for health in ("HEALTH_ERR", "unknown"):
            cluster = FakeCluster(cluster_object())
            cluster.has_converged, cluster.reason, cluster.health = False, "rolling", health
            self.refused(cluster, "Ceph is")

    def test_a_stuck_rollout_takes_no_new_version(self):
        cluster = FakeCluster(cluster_object(), target_version="v1.37.0")
        cluster.has_converged, cluster.reason, cluster.target_allowed = False, "rolling", mock.Mock()
        self.refused(cluster, "a new version may not start")

    def test_a_group_leaves_the_cluster_after_the_checks(self):
        live = cluster_object()
        live["spec"]["topology"]["workers"]["machineDeployments"].append({"name": "extra", "class": "extra", "replicas": 1})
        cluster = FakeCluster(live)
        cluster.before()
        self.assertIn('[{"name": "default", "class": "default", "replicas": 2}]', cluster.mgmt.kubectl.call_args.args[-1])

    def test_a_group_is_not_renamed_in_one_step(self):
        self.refused(FakeCluster(cluster_object(), worker_groups="other"), "add the new ones first")

    def test_a_group_with_an_osd_stays(self):
        live = cluster_object()
        live["spec"]["topology"]["workers"]["machineDeployments"].append({"name": "storage", "class": "storage", "replicas": 1})
        cluster = FakeCluster(live)
        cluster.health = "HEALTH_OK"
        cluster.api.get.side_effect = lambda kind, *_: {"items": {
            "deployments": [{"spec": {"template": {"spec": {"nodeSelector": {"kubernetes.io/hostname": "node-1"}}}}}],
            "nodes": [{"metadata": {"name": "node-1", "labels": {"node.cluster.x-k8s.io/group": "storage"}}}]}[kind]}
        self.refused(cluster, "holds an OSD")


class Fits(unittest.TestCase):
    """Every cluster's root disks, those of a rolling update too, are in the node pool at its largest."""

    @staticmethod
    def cluster(live, others, **changes):
        cluster = FakeCluster(live, **changes)
        cluster.mgmt.get.return_value = {"items": ([live] if live else []) + [
            {"metadata": {"name": name, "namespace": "ns", "annotations": {"k8s-lab.io/disk-gib": str(size)}}} for name, size in others.items()]}
        return cluster

    def test_a_new_cluster_gets_what_the_others_leave(self):
        self.cluster(None, {"mgmt-1": 110, "two": 90}).fits()
        with self.assertRaisesRegex(tool.Refused, r"80 GiB.*280 GiB.*others have 201 \(mgmt-1 110, two 91\)"):
            self.cluster(None, {"mgmt-1": 110, "two": 91}).fits()

    def test_a_live_cluster_that_grows_is_counted_once(self):
        live = cluster_object(**{"k8s-lab.io/disk-gib": "80"})
        self.cluster(live, {"mgmt-1": 110}, disk_gib=170).fits()
        with self.assertRaisesRegex(tool.Refused, "take up to 171 GiB"):
            self.cluster(live, {"mgmt-1": 110}, disk_gib=171).fits()

    def test_what_is_there_already_stays_manageable(self):
        self.cluster(cluster_object(**{"k8s-lab.io/disk-gib": "80"}), {"mgmt-1": 270}).fits()

    def test_every_plan_and_every_change_asks(self):
        for stage in ("attempt", "before"):
            with self.assertRaisesRegex(tool.Refused, "the node pool has"):
                getattr(self.cluster(cluster_object(), {"two": 270}), stage)()


class Attempt(unittest.TestCase):
    def attempt(self, gate, change):
        with mock.patch("builtins.print") as printed:
            FakeCluster(cluster_object(**gate), change=change).attempt()
        return tool.json.loads(printed.call_args.args[0])["attempt"]

    def test_the_change_that_arrived_keeps_its_number(self):
        self.assertEqual(self.attempt({"k8s-lab.io/gate": "abc.7"}, "abc"), "7")

    def test_a_change_that_did_not_gets_new_ones(self):
        for gate in ({}, {"k8s-lab.io/gate": "abc.7"}):
            self.assertNotEqual(self.attempt(gate, "def"), self.attempt(gate, "def"))


class Versions(unittest.TestCase):
    def test_support(self):
        self.assertTrue(tool.satisfies("v1.36.4", ">=1.33.0-0 <1.37.0-0"))
        self.assertFalse(tool.satisfies("v1.37.0", ">=1.33.0-0, <1.37.0-0"))

    def test_a_range_it_does_not_read_is_refused(self):
        for constraint in ("^1.36", "~1.36", "1.36.x", ">=1.33 || <1.30"):
            with self.subTest(constraint), self.assertRaises(tool.Refused):
                tool.satisfies("v1.36.4", constraint)


if __name__ == "__main__":
    unittest.main()
