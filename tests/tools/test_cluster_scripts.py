"""What the scripts that run inside a cluster decide: cluster-doctor and Ceph's daemon-follower."""

import datetime
import importlib.util
import json
import os
import pathlib
import unittest
from unittest import mock

ROOT = pathlib.Path(__file__).resolve().parents[2]


def load(path, **environment):
    spec = importlib.util.spec_from_file_location(pathlib.Path(path).stem, ROOT / path)
    module = importlib.util.module_from_spec(spec)
    with mock.patch.dict(os.environ, environment), mock.patch("ssl.create_default_context"):
        spec.loader.exec_module(module)
    return module


doctor = load("charts/cluster-doctor/files/doctor.py", NAMESPACE="cluster-doctor", BASELINE="baseline", TIMEOUT="600")
follower = load("charts/rook-cluster/files/daemon_follower.py", NAMESPACE="rook-ceph", MONITOR_COUNT="3")


def ago(minutes):
    return (datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(minutes=minutes)).strftime("%Y-%m-%dT%H:%M:%SZ")


def ceph(health="HEALTH_OK", minutes=1, message=""):
    return {"metadata": {"namespace": "rook-ceph", "name": "rook-ceph"}, "status": {"ceph": {
        "health": health, "lastChecked": ago(minutes), "details": {"MON_DOWN": {"message": message}} if message else {}}}}


class Doctor(unittest.TestCase):
    def findings(self, check, *objects):
        with mock.patch.object(doctor, "items", return_value=list(objects)):
            return [finding for finding, _, _ in check()]

    def test_nodes(self):
        ready = {"metadata": {"name": "a"}, "spec": {}, "status": {"conditions": [{"type": "Ready", "status": "True"}]}}
        gone = {"metadata": {"name": "b"}, "spec": {"unschedulable": True}, "status": {"conditions": [{"type": "Ready", "status": "Unknown"}]}}
        self.assertEqual(self.findings(doctor.nodes, ready, gone), ["node b is not Ready", "node b is cordoned"])

    def test_ceph(self):
        self.assertEqual(self.findings(doctor.ceph, ceph()), [])
        self.assertIn("HEALTH_WARN", self.findings(doctor.ceph, ceph("HEALTH_WARN"))[0])
        self.assertIn("30 minutes ago", self.findings(doctor.ceph, ceph(minutes=30.5))[0])

    def test_what_a_failed_test_left_is_no_workload(self):
        item = {"metadata": {"name": "gate", "namespace": "rook-ceph", "annotations": {"helm.sh/hook": "test"}, "generation": 1}, "spec": {}}
        with mock.patch.object(doctor, "items", return_value=[item]):
            self.assertEqual(doctor.workloads(), {})

    def run_for(self, findings_at):
        """Seconds until the doctor gives its verdict, and whether that is a pass."""
        clock = [0.0]
        with mock.patch.multiple(doctor, nodes=lambda: findings_at(clock[0]), platform=lambda: [], budgets=lambda: [], removed_apis=lambda: [],
                                 lost_volumes=lambda: [], ceph=lambda: []), \
                mock.patch.object(doctor.time, "monotonic", lambda: clock[0]), \
                mock.patch.object(doctor.time, "sleep", lambda s: clock.__setitem__(0, clock[0] + s)), \
                mock.patch.object(doctor.sys, "argv", ["doctor.py", "check"]), mock.patch("builtins.print"):
            for check in ("nodes", "platform", "budgets", "removed_apis", "lost_volumes", "ceph"):
                getattr(doctor, check).__name__ = check
            try:
                doctor.main()
                return clock[0], True
            except SystemExit:
                return clock[0], False

    def test_each_finding_has_its_own_time(self):
        slow = [("Ceph recovers", "yes", "ceph")]
        restart = [("a Pod restarts", "usually", "platform-component")]
        # Ceph for 15 minutes, and a restart that begins after 11 and takes one.
        seconds, passed = self.run_for(lambda now: (slow if now < 900 else []) + (restart if 660 <= now < 720 else []))
        self.assertTrue(passed and seconds >= 900)
        self.assertEqual(self.run_for(lambda now: restart)[1], False)
        self.assertLess(self.run_for(lambda now: [("cordoned", "no", "node-cordoned")])[0], 120)


class Follower(unittest.TestCase):
    def moved(self, state):
        """Whether the monitor c, whose node is gone, gets the new node."""
        def deployment(mon, node, up):
            return {"metadata": {"name": f"rook-ceph-mon-{mon}", "labels": {"mon": mon}}, "status": {"readyReplicas": up},
                    "spec": {"template": {"spec": {"nodeSelector": {follower.HOSTNAME: node}}}}}
        daemons = [deployment("a", "k-a-h-1", 1), deployment("b", "k-b-h-1", 1), deployment("c", "k-c-h-1", 0)]
        nodes = {n: {"metadata": {"name": n}, "spec": {}, "status": {"conditions": [{"type": "Ready", "status": "True"}],
                                                                     "addresses": [{"type": "InternalIP", "address": "10.0.0.1"}]}}
                 for n in ("k-a-h-1", "k-b-h-1", "k-c-h-2")}
        patched = []

        def call(path, method="GET", body=None):
            if method == "PATCH":
                patched.append(path)
            if "cephclusters" in path:
                return {"items": [state]}
            if "configmaps" in path:
                return {"metadata": {"resourceVersion": "1"}, "data": {"mapping": json.dumps({"node": {}})}}
            return {"items": daemons}
        with mock.patch.object(follower, "call", call), mock.patch("builtins.print"):
            follower.follow("rook-ceph-mon", nodes)
        return bool(patched)

    def test_a_monitor_moves_only_while_the_others_are_the_quorum(self):
        self.assertTrue(self.moved(ceph("HEALTH_WARN", 1, "1/3 mons down, quorum a,b")))
        # b is Ready, but still copies: the quorum is another one, or none answers any more.
        self.assertFalse(self.moved(ceph("HEALTH_WARN", 1, "1/3 mons down, quorum a,c")))
        self.assertFalse(self.moved(ceph("HEALTH_WARN", 5, "1/3 mons down, quorum a,b")))
        self.assertFalse(self.moved(ceph()))


if __name__ == "__main__":
    unittest.main()
