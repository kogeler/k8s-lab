"""tests/suites.yml covers every scenario, and the jobs of CI follow from it."""

import importlib.util
import pathlib
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("test_suites", ROOT / "scripts" / "test_suites.py")
suites = importlib.util.module_from_spec(spec)
spec.loader.exec_module(suites)


class Suites(unittest.TestCase):
    def test_every_scenario_is_in_a_suite(self):
        scenarios = {p.parent.name for p in (ROOT / "tests/molecule").glob("*/molecule.yml")} - {"gha"}
        self.assertEqual({s for suite in suites.config()["suites"].values() for s in suite["scenarios"]}, scenarios)

    def test_sizes_exist_and_a_runner_gets_the_small_one_only(self):
        known = suites.config()
        for name, suite in known["suites"].items():
            self.assertIn(suite["size"], known["sizes"], name)
            self.assertTrue(suite["size"] == "small" or not suite["ci"], name)

    def test_the_jobs_of_ci(self):
        jobs = {job["id"]: job for job in suites.matrix()}
        self.assertEqual(len(jobs), len(suites.matrix()))
        self.assertEqual({job["host"] for job in jobs.values()}, {"runner", "vm"})
        self.assertEqual(jobs["alt-vars-vm"]["vars"], "alt-vars.yml")
        self.assertEqual(jobs["workload-lxc-runner"]["scenarios"], "management workload-lxc")
        self.assertNotIn("storage-vm", jobs)
        self.assertNotIn("ceph-runner", jobs)

    def test_going_on_starts_at_the_scenario_and_keeps_the_vm(self):
        known = suites.config()
        one = suites.Run("substrate", known["suites"]["substrate"], known["sizes"]["small"])
        self.assertEqual([what for what, _ in one.steps(None)], ["a new test VM", "substrate", "pool", "bootstrap"])
        self.assertEqual(one.steps("pool"), [("pool", ["test-pool"]), ("bootstrap", ["test-bootstrap"])])


if __name__ == "__main__":
    unittest.main()
