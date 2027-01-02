"""tests/suites.yml covers every scenario and every example, and the jobs of CI follow from it."""

import contextlib
import importlib.util
import io
import pathlib
import signal
import tempfile
import unittest
from unittest import mock

ROOT = pathlib.Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("test_suites", ROOT / "scripts" / "test_suites.py")
suites = importlib.util.module_from_spec(spec)
spec.loader.exec_module(suites)


class Suites(unittest.TestCase):
    def test_every_scenario_and_example_is_in_a_suite(self):
        scenarios = {p.parent.name for p in (ROOT / "tests/molecule").glob("*/molecule.yml")} - {"gha"}
        examples = {p.parent.name for p in (ROOT / "examples").glob("*/Makefile")}
        self.assertEqual({s for suite in suites.config()["suites"].values() for s in suite["scenarios"]}, scenarios | examples)

    def test_sizes_exist_and_a_runner_gets_the_small_one_only(self):
        known = suites.config()
        for name, suite in known["suites"].items():
            self.assertIn(suite["size"], known["sizes"], name)
            self.assertTrue(suite["size"] == "small" or not suite["ci"], name)

    def test_the_jobs_of_ci(self):
        jobs = {job["name"]: job for job in suites.matrix()}
        self.assertEqual(jobs["alt-vars"]["vars"], "alt-vars.yml")
        self.assertEqual(jobs["workload-lxc"]["scenarios"], "management workload-lxc")
        self.assertNotIn("storage", jobs)
        self.assertNotIn("ceph", jobs)

    def test_running_vms_keep_what_they_have_not_taken_yet(self):
        stats = "Domain: 'a'\n  balloon.current=8388608\n  balloon.maximum=9999999\n  balloon.rss=2097152\nDomain: 'b'\n  balloon.current=1048576\n  balloon.rss=1572864\n"
        self.assertEqual(suites.still_to_take_mb(stats), 5632)
        self.assertEqual(suites.still_to_take_mb(""), 0)

    def test_going_on_starts_at_the_scenario_and_keeps_the_vm(self):
        known = suites.config()
        one = suites.Run("substrate", known["suites"]["substrate"], known["sizes"]["small"])
        self.assertEqual([what for what, _ in one.steps(None)], ["a new test VM", "substrate", "pool", "bootstrap"])
        self.assertEqual(one.steps("pool"), [("pool", ["test-pool"]), ("bootstrap", ["test-bootstrap"])])


class Stands(unittest.TestCase):
    """Real runs of a checkout whose targets only write down that they were called."""

    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = pathlib.Path(scratch.name)
        (self.root / "tests").mkdir()
        (self.root / "tests/suites.yml").write_text(
            "sizes: {small: {K8SLAB_MEM_MB: 10}}\n"
            "suites: {bad: {size: small, scenarios: [bad]}, a: {size: small, scenarios: [a]}, b: {size: small, scenarios: [b]},\n"
            "         kept: {size: small, keep: true, scenarios: [kept]}}\n")
        self.calls = self.root / "calls"
        (self.root / "Makefile").write_text(
            f"vm-destroy vm-up test-a test-b test-bad test-kept:\n\t@echo $@ $$K8SLAB_VM_PREFIX >> {self.calls}\n\t@[ $@ != test-bad ]\n")
        self.domains = set()
        for name, value in {"ROOT": self.root, "STANDS": self.root / ".cache/stands", "POLL": 0.01, "domains": lambda: self.domains}.items():
            patch = mock.patch.object(suites, name, value)
            patch.start()
            self.addCleanup(patch.stop)
        for number in (signal.SIGINT, signal.SIGTERM):
            self.addCleanup(signal.signal, number, signal.getsignal(number))

    def run_suites(self, *names, jobs=1, memory=100, first=None):
        """The exit code and the calls of this run, each `<target> <suite>`."""
        before = len(self.calls.read_text().splitlines()) if self.calls.exists() else 0
        self.said = io.StringIO()
        with mock.patch.object(suites, "free_memory_mb", lambda: suites.RESERVE_MB + memory), contextlib.redirect_stdout(self.said):
            code = suites.run(list(names), jobs, first)
        return code, [line.replace("k8slab_", "").rstrip("_") for line in self.calls.read_text().splitlines()[before:]]

    def stands(self):
        return {p.name for p in (self.root / ".cache/stands").iterdir() if p.is_dir()}

    def test_one_that_passed_goes(self):
        code, calls = self.run_suites("a", "b")
        self.assertEqual((code, self.stands()), (0, set()))
        self.assertEqual(calls[:4], ["vm-destroy a", "vm-up a", "test-a a", "vm-destroy a"])

    def test_one_that_failed_stays_with_its_memory(self):
        code, calls = self.run_suites("bad", "a", memory=15)
        self.assertEqual((code, self.stands()), (1, {"bad"}))
        self.assertNotIn("vm-up a", calls)
        # The next run makes it a new one.
        self.assertEqual(self.run_suites("bad")[1], ["vm-destroy bad", "vm-up bad", "test-bad bad"])

    def test_one_to_keep_stays(self):
        code, calls = self.run_suites("a", "kept")
        self.assertEqual((code, self.stands()), (0, {"kept"}))
        self.assertEqual(calls[-3:], ["vm-destroy kept", "vm-up kept", "test-kept kept"])
        self.assertIn("kept: .cache/stands/kept/, its VM k8slab_kept_host", self.said.getvalue())

    def test_no_run_replaces_it(self):
        self.domains = {"k8slab_kept_host"}
        with self.assertRaisesRegex(SystemExit, "suites-destroy SUITE=kept"):
            self.run_suites("a", "kept")
        self.domains = set()
        self.run_suites("kept")
        with self.assertRaisesRegex(SystemExit, "kept has a stand"):
            self.run_suites()
        self.assertEqual(self.run_suites("kept", first="kept", memory=0), (0, ["test-kept kept"]))
        self.assertEqual(self.stands(), {"kept"})

    def test_only_its_name_removes_it(self):
        self.run_suites("bad", "kept", jobs=2)
        with contextlib.redirect_stdout(io.StringIO()):
            suites.destroy([])
            self.assertEqual(self.stands(), {"kept"})
            suites.destroy(["kept"])
        self.assertEqual(self.stands(), set())


if __name__ == "__main__":
    unittest.main()
