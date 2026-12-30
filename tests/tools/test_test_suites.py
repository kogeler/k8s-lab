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


if __name__ == "__main__":
    unittest.main()
