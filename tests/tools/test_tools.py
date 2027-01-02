"""tools.mk and scripts/tools.sh: which programs a target runs, whatever shell `make` is called from."""
import os
import pathlib
import shutil
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]
MAKEFILE = """\
SHELL := /bin/bash
include tools.mk
VARS :=
.PHONY: show nested help
show:
	@helm version
	@python3 --version
	@echo "helm $(HELM)"
	@echo "VARS=[$(VARS)] KUBECONFIG=[$$KUBECONFIG] ANSIBLE_CONFIG=[$$ANSIBLE_CONFIG] TF_CLI_ARGS=[$$TF_CLI_ARGS] PYTHONPATH=[$$PYTHONPATH]"
	@$(MAKE) --no-print-directory nested
nested:
	@echo "nested $$(command -v helm)"
kubectl:
	@kubectl get nodes
help:
	@echo "no program needed"
"""


class Tools(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        base = pathlib.Path(scratch.name)
        self.root, self.programs, self.caller = base / "k8s-lab", base / "programs", base / "caller"
        for directory in (self.root / "scripts", self.programs, self.caller):
            directory.mkdir(parents=True)
        shutil.copy(ROOT / "tools.mk", self.root)
        shutil.copy(ROOT / "scripts/tools.sh", self.root / "scripts")
        (self.root / "Makefile").write_text(MAKEFILE)
        (self.root / ".tool-versions").write_text("uv 1.2.3\nhelm 4.3.2\nkubectl 1.37.2\n")
        (self.root / ".python-version").write_text("3.14\n")
        for name in ("pyproject.toml", "uv.lock"):
            (self.root / name).write_text("")
        self.program("python", "Python 3.14.4")
        self.program("helm", "v4.3.2+gabc")
        # `uv sync` makes .venv; each time it does, a line more.
        self.program("uv", "uv 1.2.3", 'if [ "$1" = sync ]; then mkdir -p .venv/bin; ln -sf "$(dirname "$0")/python" .venv/bin/python3; echo x >> synced; fi')
        self.list("uv", "python", "helm")

    def program(self, name, says, does="", where=None):
        file = (where or self.programs) / name
        file.write_text(f"#!/bin/sh\necho '{says}'\n{does}\n")
        file.chmod(0o755)
        return file

    def list(self, *names, **others):
        paths = {**{name: self.programs / name for name in names}, **others}
        (self.root / ".tool-paths").write_text("# a comment\n\n" + "".join(f"{name}  {path}\n" for name, path in paths.items()))

    def make(self, target="show", **environment):
        return subprocess.run(["make", target], cwd=self.root, capture_output=True, text=True,
                              env={"PATH": os.environ["PATH"], "HOME": str(self.root), **environment})

    def refused(self, *reasons):
        done = self.make()
        self.assertNotEqual(done.returncode, 0)
        for reason in reasons:
            self.assertIn(reason, done.stderr)
        self.assertEqual(done.stdout, "")
        self.assertFalse((self.root / "synced").exists())

    def test_the_callers_shell_decides_nothing(self):
        for name in ("helm", "python3", "uv"):
            self.program(name, "the caller's", where=self.caller)
        done = self.make(PATH=f"{self.caller}:{os.environ['PATH']}", VARS="x", KUBECONFIG="x", ANSIBLE_CONFIG="x", TF_CLI_ARGS="x", PYTHONPATH="x",
                         HELM="x", TOOL_PATHS="x", K8S_LAB_TOOLS_READY=str(self.root))
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(done.stdout.splitlines(), [
            "v4.3.2+gabc", "Python 3.14.4", f"helm {self.root}/.cache/bin/helm",
            "VARS=[] KUBECONFIG=[] ANSIBLE_CONFIG=[] TF_CLI_ARGS=[] PYTHONPATH=[]", f"nested {self.root}/.cache/bin/helm"])

    def test_packages_are_installed_when_their_list_changes(self):
        synced = self.root / "synced"
        for _ in range(2):
            self.assertEqual(self.make().returncode, 0)
        self.assertEqual(synced.read_text(), "x\n")
        (self.root / "uv.lock").write_text("another")
        self.assertEqual(self.make().returncode, 0)
        self.assertEqual(synced.read_text(), "x\nx\n")

    def test_no_list(self):
        (self.root / ".tool-paths").unlink()
        self.refused(".tool-paths.example")
        self.assertEqual(self.make("help").stdout, "no program needed\n")

    def test_everything_wrong_is_said_at_once(self):
        self.program("helm", "v4.3.1")
        self.list("uv", "helm", python=self.programs / "nowhere", kubectl="kubectl", jq="/usr/bin/jq")
        self.refused("helm 4.3.2 is wanted", "is 4.3.1", "nowhere is no program", "'kubectl' is no full path", "jq: neither in .tool-versions")

    def test_kubectl_by_its_minor_version(self):
        self.program("kubectl", "Client Version: v1.37.3-gke.000")
        self.list("uv", "python", "helm", "kubectl")
        self.assertEqual(self.make("kubectl").returncode, 0)
        (self.root / "synced").unlink()
        self.program("kubectl", "Client Version: v1.36.7-dispatcher")
        self.refused("kubectl 1.37.2 is wanted", "is 1.36.7")

    def test_a_program_left_out_is_not_the_systems(self):
        self.program("kubectl", "the caller's", where=self.caller)
        done = self.make("kubectl", PATH=f"{self.caller}:{os.environ['PATH']}")
        self.assertNotEqual(done.returncode, 0)
        self.assertIn("kubectl 1.37.2 is not in", done.stderr)


if __name__ == "__main__":
    unittest.main()
