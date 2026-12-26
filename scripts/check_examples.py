#!/usr/bin/env python3
"""Fail when an example (examples/*/) and the repository disagree.

An example is a deployment repository in the small, so it repeats what the repository pins:
  * `.tool-versions` is the root's;
  * `ansible/collections/requirements.yml` names the collections of ansible/requirements.lock.yml;
  * `ansible/inventory/group_vars/all.yml` sets every common variable of the reference
    tests/playbooks/group_vars/all.yml and no other, with the same versions and checksums;
  * `ansible/playbooks/management.yml` runs the roles of tests/playbooks/management.yml.
"""
from __future__ import annotations

import pathlib
import sys

import yaml

ROOT = pathlib.Path(__file__).resolve().parent.parent
PINS = ("_version", "_sha256")


def load(path: pathlib.Path):
    return yaml.safe_load(path.read_text())


def tasks(path: pathlib.Path) -> list:
    return [task["ansible.builtin.import_role"] for task in load(path)[0]["tasks"]]


def main() -> int:
    errors: list[str] = []
    reference = {k: v for k, v in load(ROOT / "tests/playbooks/group_vars/all.yml").items() if k.startswith("k8s_lab_")}
    for example in sorted(p for p in (ROOT / "examples").iterdir() if p.is_dir()):
        where = example.relative_to(ROOT)
        if (example / ".tool-versions").read_text() != (ROOT / ".tool-versions").read_text():
            errors.append(f"{where}/.tool-versions is not the root's")
        if load(example / "ansible/collections/requirements.yml") != load(ROOT / "ansible/requirements.lock.yml"):
            errors.append(f"{where}/ansible/collections/requirements.yml: not the versions of ansible/requirements.lock.yml")
        own = {k: v for k, v in load(example / "ansible/inventory/group_vars/all.yml").items() if k.startswith("k8s_lab_")}
        for name in sorted(reference.keys() ^ own.keys()):
            errors.append(f"{where}: {name} is set {'in the example only' if name in own else 'in the reference only'}")
        for name in sorted(reference.keys() & own.keys()):
            if name.endswith(PINS) and own[name] != reference[name]:
                errors.append(f"{where}: {name} is {own[name]}, the reference has {reference[name]}")
        if tasks(example / "ansible/playbooks/management.yml") != tasks(ROOT / "tests/playbooks/management.yml"):
            errors.append(f"{where}/ansible/playbooks/management.yml: other roles than tests/playbooks/management.yml")
    for error in errors:
        print(f"examples: {error}", file=sys.stderr)
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
