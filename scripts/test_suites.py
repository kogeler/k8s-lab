#!/usr/bin/env python3
"""Run the suites of tests/suites.yml, each on a test VM of its own.

  test_suites.py list                       the suites, their VMs and scenarios
  test_suites.py matrix                     the jobs of CI, as JSON for a GitHub Actions matrix
  test_suites.py run [--jobs N] [--from SCENARIO] [SUITE ...]
  test_suites.py destroy                    remove the VMs and stands that failed suites left

A run copies the checkout to .cache/stands/<suite>/, so the work in it goes on meanwhile, and there
calls the same targets a developer does: `make vm-destroy`, `make vm-up`, `make test-<scenario>`. At
most N suites run at once, and no more than the free memory holds. A suite stops at its first
failure, the others go on; its VM stays for a look, and `--from` repeats it on that VM, with the
checkout as it is now, from the scenario that failed. The VM of a suite that passed is removed.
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


class Run:
    """One suite on its stand."""

    def __init__(self, name: str, suite: dict, size: dict):
        self.name, self.suite, self.memory = name, suite, size["K8SLAB_MEM_MB"]
        self.dir, self.log = STANDS / name, STANDS / f"{name}.log"
        self.env = {**os.environ, **{k: str(v) for k, v in size.items()}, "K8SLAB_VM_PREFIX": f"k8slab_{name}_"}
        # Options and variables of the `make` that called this script are not the stand's.
        for inherited in ("MAKEFLAGS", "MFLAGS", "MAKEOVERRIDES", "MAKELEVEL", "VARS"):
            self.env.pop(inherited, None)
        self.env["TERRAFORM"] = suite.get("terraform", "terraform")
        self.process: subprocess.Popen | None = None
        self.result, self.minutes = "not started", 0

    def say(self, what: str) -> None:
        # One write: the suites report from threads.
        print(f"{time.strftime('%H:%M:%S')} {self.name}: {what}\n", end="", flush=True)

    def copy(self) -> None:
        for directory in (self.dir / ".artifacts", self.dir / ".cache"):
            directory.mkdir(parents=True, exist_ok=True)
        subprocess.run(["rsync", "--archive", "--delete", *(f"--exclude={e}" for e in NOT_COPIED), f"{ROOT}/", f"{self.dir}/"],
                       check=True)

    def make(self, *arguments: str) -> bool:
        with self.log.open("a") as log:
            self.process = subprocess.Popen(["make", *arguments], cwd=self.dir, env=self.env, stdin=subprocess.DEVNULL,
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
            self.remove()
        except (OSError, subprocess.SubprocessError) as error:
            self.result = f"FAILED: {error}"
            self.say(self.result)
        finally:
            self.minutes = round((time.monotonic() - started) / 60)

    def remove(self) -> bool:
        """The VM, then the copy of the checkout; the log stays."""
        if not self.make("vm-destroy"):
            self.say(f"FAILED: its VM is not removed; log {self.log.relative_to(ROOT)}")
            return False
        shutil.rmtree(self.dir)
        return True

    def release(self) -> str:
        """The kernel of the VM, as `make vm-up` said."""
        found = re.findall(r"^== the test VM runs kernel (\S+)", self.log.read_text(errors="replace"), re.M) if self.log.exists() else []
        return found[-1] if found else "?"


def run(names: list[str], jobs: int, first: str | None) -> int:
    known = config()
    unknown = [name for name in names if name not in known["suites"]]
    if unknown:
        sys.exit(f"ERROR: no such suite: {' '.join(unknown)}")
    if first and (len(names) != 1 or first not in known["suites"][names[0]]["scenarios"]):
        sys.exit("ERROR: --from takes a scenario of the one suite it repeats")
    waiting = [Run(name, suite, known["sizes"][suite["size"]])
               for name, suite in known["suites"].items() if not names or name in names]
    everything, running = list(waiting), []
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
        running = [(one, thread) for one, thread in running if thread.is_alive()]
        free = memory - sum(one.memory for one, _ in running)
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
            time.sleep(2)

    print("\n| Suite | Kernel | Result | Minutes |\n|---|---|---|---|")
    for one in everything:
        print(f"| {one.name} ({', '.join(one.suite['scenarios'])}) | {one.release()} | {one.result} | {one.minutes} |")
    return 0 if all(one.result == "passed" for one in everything) else 1


def destroy() -> int:
    known, failed = config(), 0
    for name, suite in known["suites"].items():
        one = Run(name, suite, known["sizes"][suite["size"]])
        if one.dir.is_dir():
            one.say("removing its VM and its copy of the checkout")
            failed += not one.remove()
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
    for name in ("list", "matrix", "destroy"):
        commands.add_parser(name)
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
    return {"list": show, "destroy": destroy}[options.command]()


if __name__ == "__main__":
    sys.exit(main())
