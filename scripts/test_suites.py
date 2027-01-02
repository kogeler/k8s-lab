#!/usr/bin/env python3
"""Run the suites of tests/suites.yml, each on a test VM of its own.

  test_suites.py list                       the suites, their VMs and scenarios
  test_suites.py matrix                     the jobs of CI, as JSON for a GitHub Actions matrix
  test_suites.py run [--jobs N] [--from SCENARIO] [SUITE ...]
  test_suites.py destroy [SUITE ...]        remove the stands of these suites, else of all without `keep`

A run copies the checkout to .cache/stands/<suite>/, so the work in it goes on meanwhile, and there
calls the same targets a developer does: `make vm-destroy`, `make vm-up`, `make test-<scenario>`. At
most N suites run at once, and no more than the free memory holds. A suite stops at its first
failure, the others go on; its VM stays for a look, and `--from` repeats it on that VM, with the
checkout as it is now, from the scenario that failed. The VM of a suite that passed is removed.

With `keep: true` in tests/suites.yml it stays, with what is deployed in it, until somebody calls
`destroy` with the suite's name; a run refuses to replace it.
"""
from __future__ import annotations

import argparse
import json
import os
import pathlib
import re
import shutil
import signal
import subprocess
import sys
import threading
import time

import yaml

ROOT = pathlib.Path(__file__).resolve().parent.parent
STANDS = ROOT / ".cache" / "stands"
# Left to the machine itself when the free memory is shared out.
RESERVE_MB = 8192
# Seconds between two looks at the suites that run.
POLL = 2
# What a checkout has of its own: state, caches, the results of other runs.
NOT_COPIED = ["/.git", "/.venv", "/.cache", "/.artifacts", "/tmp", ".vagrant", ".terraform", "terraform.tfstate*",
              "/examples/*/credentials/*", "/examples/*/ansible/collections/ansible_collections"]


def config() -> dict:
    return yaml.safe_load((ROOT / "tests/suites.yml").read_text())


def matrix() -> list[dict]:
    """One job per suite a runner has room for."""
    return [{"name": name, "scenarios": " ".join(suite["scenarios"]), "vars": suite.get("vars", ""),
             "terraform": suite.get("terraform", "terraform"),
             "opt_root": suite.get("opt_root", "/opt/capi-lab")}
            for name, suite in config()["suites"].items() if suite.get("ci", True)]


def still_to_take_mb(stats: str) -> int:
    """What running VMs may yet take: their size less what they hold (`virsh domstats --balloon`)."""
    size, held = (sum(int(kib) for kib in re.findall(rf"balloon\.{key}=(\d+)", stats)) for key in ("current", "rss"))
    return max(0, size - held) // 1024


def free_memory_mb() -> int:
    available = int(re.search(r"MemAvailable:\s+(\d+)", pathlib.Path("/proc/meminfo").read_text()).group(1)) // 1024
    try:
        stats = subprocess.run(["virsh", "-c", "qemu:///system", "domstats", "--state", "--balloon", "--list-running"], capture_output=True, text=True, timeout=30).stdout
    except (OSError, subprocess.TimeoutExpired):
        stats = ""
    return available - still_to_take_mb(stats)


def domains() -> set[str]:
    """Every VM libvirt knows, running or not."""
    try:
        return set(subprocess.run(["virsh", "-c", "qemu:///system", "list", "--all", "--name"], capture_output=True, text=True, timeout=30).stdout.split())
    except (OSError, subprocess.TimeoutExpired):
        return set()


class Run:
    """One suite on its stand."""

    def __init__(self, name: str, suite: dict, size: dict):
        self.name, self.suite, self.memory = name, suite, size["K8SLAB_MEM_MB"]
        self.dir, self.log = STANDS / name, STANDS / f"{name}.log"
        prefix = f"k8slab_{name}_"
        self.domain = f"{prefix}host"
        self.env = {**os.environ, **{k: str(v) for k, v in size.items()}, "K8SLAB_VM_PREFIX": prefix}
        # Options and variables of the `make` that called this script are not the stand's.
        for inherited in ("MAKEFLAGS", "MFLAGS", "MAKEOVERRIDES", "MAKELEVEL", "VARS"):
            self.env.pop(inherited, None)
        self.given = [f"TERRAFORM={suite['terraform']}"] if "terraform" in suite else []
        self.process: subprocess.Popen | None = None
        self.result, self.minutes = "not started", 0

    def say(self, what: str) -> None:
        # One write: the suites report from threads.
        print(f"{time.strftime('%H:%M:%S')} {self.name}: {what}\n", end="", flush=True)

    def there(self) -> bool:
        """Whether an earlier run left its stand."""
        return self.dir.is_dir() or self.domain in domains()

    def copy(self) -> None:
        for directory in (self.dir / ".artifacts", self.dir / ".cache"):
            directory.mkdir(parents=True, exist_ok=True)
        subprocess.run(["rsync", "--archive", "--delete", *(f"--exclude={e}" for e in NOT_COPIED), f"{ROOT}/", f"{self.dir}/"],
                       check=True)

    def make(self, *arguments: str) -> bool:
        with self.log.open("a") as log:
            self.process = subprocess.Popen(["make", *arguments, *self.given], cwd=self.dir, env=self.env, stdin=subprocess.DEVNULL,
                                            stdout=log, stderr=subprocess.STDOUT, start_new_session=True)
            return self.process.wait() == 0

    def steps(self, first: str | None) -> list[tuple[str, list[str]]]:
        variables = [f"VARS={self.suite['vars']}"] if "vars" in self.suite else []
        scenarios = [(s, [f"test-{s}", *variables]) for s in self.suite["scenarios"]]
        if first:
            return scenarios[self.suite["scenarios"].index(first):]
        return [("a new test VM", ["vm-destroy", "vm-up"]), *scenarios]

    def run(self, first: str | None) -> None:
        started = time.monotonic()
        try:
            self.copy()
            if self.log.exists():
                self.log.replace(self.log.with_suffix(".previous.log"))
            for what, target in self.steps(first):
                self.result, since = f"FAILED: {what}", time.monotonic()
                self.say(f"{what} …")
                if not self.make(*target):
                    self.say(f"FAILED: {what}; log {self.log.relative_to(ROOT)}, the VM is kept")
                    return
                self.say(f"{what} passed in {(time.monotonic() - since) / 60:.0f} min")
            self.result = "passed"
            if not self.suite.get("keep"):
                self.remove()
        except (OSError, subprocess.SubprocessError) as error:
            self.result = f"FAILED: {error}"
            self.say(self.result)
        finally:
            self.minutes = round((time.monotonic() - started) / 60)

    def remove(self) -> bool:
        """The VM, then the copy of the checkout; the log stays."""
        if not self.make("vm-destroy"):
            self.result = "FAILED: its VM is not removed"
            self.say(f"{self.result}; log {self.log.relative_to(ROOT)}")
            return False
        shutil.rmtree(self.dir)
        return True

    def release(self) -> str:
        """The kernel of the VM, as `make vm-up` said."""
        found = re.findall(r"^== the test VM runs kernel (\S+)", self.log.read_text(errors="replace"), re.M) if self.log.exists() else []
        return found[-1] if found else "?"


def chosen(names: list[str]) -> list[Run]:
    """These suites, else all, in the order of the file."""
    known = config()
    unknown = [name for name in names if name not in known["suites"]]
    if unknown:
        sys.exit(f"ERROR: no such suite: {' '.join(unknown)}")
    return [Run(name, suite, known["sizes"][suite["size"]]) for name, suite in known["suites"].items() if not names or name in names]


def run(names: list[str], jobs: int, first: str | None) -> int:
    waiting = chosen(names)
    if first:
        if len(names) != 1 or first not in waiting[0].suite["scenarios"]:
            sys.exit("ERROR: --from takes a scenario of the one suite it repeats")
        # Its VM has its memory; one that is off is asked for by `make vm-up`.
        waiting[0].memory = 0
    else:
        for one in waiting:
            if one.suite.get("keep") and one.there():
                sys.exit(f"ERROR: {one.name} has a stand, which a run does not replace: `make suites-destroy SUITE={one.name}` removes it, "
                         f"`make test-suite SUITE={one.name} FROM=<scenario>` goes on with it")
    everything, running, stay = list(waiting), [], []
    memory = free_memory_mb() - RESERVE_MB
    print(f"== {len(waiting)} suites, at most {jobs} at once in {memory // 1024} GiB of memory; logs in {STANDS.relative_to(ROOT)}/", flush=True)

    def stop(*_):
        for one, _thread in running:
            if one.process and one.process.poll() is None:
                os.killpg(one.process.pid, signal.SIGTERM)
        os._exit(130)

    signal.signal(signal.SIGINT, stop)
    signal.signal(signal.SIGTERM, stop)
    while waiting or running:
        # A VM that stays keeps its memory.
        stay += [one for one, thread in running if not thread.is_alive() and one.dir.is_dir()]
        running = [(one, thread) for one, thread in running if thread.is_alive()]
        free = memory - sum(one.memory for one in [*(one for one, _ in running), *stay])
        fitting = next((one for one in waiting if one.memory <= free), None)
        if fitting and len(running) < jobs:
            waiting.remove(fitting)
            thread = threading.Thread(target=fitting.run, args=(first,), daemon=True)
            thread.start()
            running.append((fitting, thread))
        elif waiting and not running:
            for one in waiting:
                one.result = f"FAILED: needs {one.memory // 1024} GiB of free memory"
            waiting = []
        else:
            time.sleep(POLL)

    print("\n| Suite | Kernel | Result | Minutes |\n|---|---|---|---|")
    for one in everything:
        print(f"| {one.name} ({', '.join(one.suite['scenarios'])}) | {one.release()} | {one.result} | {one.minutes} |")
    if stay:
        print("\n== these stands stay until `make suites-destroy SUITE=<name>`:")
    for one in stay:
        print(f"   {one.name}: {one.dir.relative_to(ROOT)}/, its VM {one.domain}: ssh -F {one.dir.relative_to(ROOT)}/tests/vagrant/debian13/.vagrant/ssh-config host")
    return 0 if all(one.result == "passed" for one in everything) else 1


def destroy(names: list[str]) -> int:
    failed = 0
    for one in chosen(names):
        if not names and one.suite.get("keep") and one.there():
            one.say(f"stays; SUITE={one.name} removes it")
        elif one.there():
            one.say("removing its VM and its copy of the checkout")
            if not one.dir.is_dir():
                one.copy()
            failed += not one.remove()
        elif names:
            one.say("has no stand")
    return 1 if failed else 0


def room(memory: int) -> int:
    """Refuses a VM the machine has no memory for: it would take it bit by bit, until the kernel kills the largest process."""
    free = free_memory_mb() - RESERVE_MB
    if memory <= free:
        return 0
    print(f"ERROR: a VM of {memory // 1024} GiB, and {max(0, free) // 1024} GiB are free besides what running VMs may still take "
          f"and {RESERVE_MB // 1024} GiB for the machine itself", file=sys.stderr)
    return 1


def show() -> int:
    known = config()
    for name, suite in known["suites"].items():
        size = known["sizes"][suite["size"]]
        where = "local and CI" if suite.get("ci", True) else "local"
        print(f"{name:19} {size['K8SLAB_MEM_MB'] // 1024:3} GiB {size['K8SLAB_VCPUS']:3} vCPUs  {where:13} {' '.join(suite['scenarios'])}"
              f"{' VARS=' + suite['vars'] if 'vars' in suite else ''}{' TERRAFORM=' + suite['terraform'] if 'terraform' in suite else ''}")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    commands = parser.add_subparsers(dest="command", required=True)
    for name in ("list", "matrix"):
        commands.add_parser(name)
    commands.add_parser("destroy").add_argument("suites", nargs="*")
    runner = commands.add_parser("run")
    runner.add_argument("--jobs", type=int, default=1)
    runner.add_argument("--from", dest="first")
    runner.add_argument("suites", nargs="*")
    commands.add_parser("room").add_argument("memory", type=int, help="MiB of a new VM")
    options = parser.parse_args()
    if options.command == "matrix":
        print(json.dumps({"include": matrix()}))
        return 0
    if options.command == "room":
        return room(options.memory)
    if options.command == "run":
        return run(options.suites, options.jobs, options.first)
    if options.command == "destroy":
        return destroy(options.suites)
    return show()


if __name__ == "__main__":
    sys.exit(main())
