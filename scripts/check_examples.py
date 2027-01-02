#!/usr/bin/env python3
"""Fail when an example (examples/*/) and the repository disagree.

An example is a deployment repository in the small, so it repeats what the repository pins:
  * `.tool-versions` is the root's;
  * `ansible/collections/requirements.yml` names the collections of ansible/requirements.lock.yml;
  * `ansible/inventory/group_vars/all.yml` sets every common variable of the reference
    tests/playbooks/group_vars/all.yml and no other, with the same versions and checksums;
  * `ansible/playbooks/management.yml` runs the roles of tests/playbooks/management.yml.

And with itself, where it has alert rules (terraform/clusters/*/platform/alerts/platform/):
  * each rule has the fields all of them have, a name of its own (two rules share one only as its two levels), a
    severity the routes know, a summary and a description;
  * what the two levels of a rule say they are about is in the `equal` of the inhibition between them;
  * the routes name no rule that does not exist; one that mutes another by name fires before it and ends after it;
  * ALERTING.md lists exactly the rules there are, with the same levels and delays.
"""
from __future__ import annotations

import pathlib
import re
import sys

import yaml

ROOT = pathlib.Path(__file__).resolve().parent.parent
PINS = ("_version", "_sha256")
# What vmalert knows of a rule: with a typing mistake in `for` or `keep_firing_for` it would be taken without.
FIELDS = {"alert", "expr", "for", "keep_firing_for", "labels", "annotations"}


def load(path: pathlib.Path):
    return yaml.safe_load(path.read_text())


def tasks(path: pathlib.Path) -> list:
    return [task["ansible.builtin.import_role"] for task in load(path)[0]["tasks"]]


def minutes(duration: str | None) -> int:
    """Of `for` and `keep_firing_for`, which have one unit here."""
    return int(duration[:-1]) * {"m": 1, "h": 60}[duration[-1]] if duration else 0


def named(matchers: list[str]) -> list[str]:
    """The rules that matchers name: `alertname="A"`, `alertname=~"A|B"`."""
    return [name for m in matchers if m.startswith("alertname") for name in m.split('"')[1].split("|")]


def check_alerts(platform: pathlib.Path, catalogue: pathlib.Path) -> list[str]:
    errors, seen, delay, spans, groups = [], {}, {}, {}, []
    routes = yaml.safe_load(load(platform / "helm-values-alertmanager.yaml")["objects"]["alertmanager"]["spec"]["configRawYaml"])
    equal = next(r for r in routes["inhibit_rules"] if r["source_matchers"] == ['severity="critical"'])["equal"]
    for path in sorted((platform / "alerts/platform").glob("*.y*ml")):
        for group in load(path)["groups"]:
            groups.append(group["name"])
            for rule in group["rules"]:
                name, severity = rule["alert"], rule.get("labels", {}).get("severity")
                where = f"{path.relative_to(ROOT)}: {name}"
                if extra := rule.keys() - FIELDS:
                    errors.append(f"{where} has unknown fields: {', '.join(sorted(extra))}")
                if severity not in ("critical", "warning"):
                    errors.append(f"{where}: severity is {severity}, not critical or warning")
                if "keep_firing_for" not in rule:
                    errors.append(f"{where} has no keep_firing_for: a gap in the metrics would end the alert")
                if rule.get("annotations", {}).keys() != {"summary", "description"}:
                    errors.append(f"{where} needs a summary and a description, nothing else")
                if severity in seen.setdefault(name, {}):
                    errors.append(f"{where} is there twice as {severity}")
                delay[name, severity] = rule.get("for", "at once")
                spans[name, severity] = minutes(rule.get("for")), minutes(rule.get("keep_firing_for"))
                seen[name][severity] = set(re.findall(r"\$labels\.(\w+)", str(rule.get("annotations"))))
    for name in sorted({g for g in groups if groups.count(g) > 1}):
        errors.append(f"{platform.relative_to(ROOT)}/alerts/platform: two groups are called {name}")
    for name, by_level in seen.items():
        if len(by_level) > 1 and (missing := set.union(*by_level.values()) - set(equal)):
            errors.append(f"helm-values-alertmanager.yaml: {name} has two levels and its labels {', '.join(sorted(missing))} are not in `equal`")
    for rule in routes["inhibit_rules"]:
        sources, targets = (named(rule[side]) for side in ("source_matchers", "target_matchers"))
        errors += [f"helm-values-alertmanager.yaml names {name}, which is no rule" for name in sorted({*sources, *targets} - seen.keys())]
        first = [span for (name, _), span in spans.items() if name in sources]
        for (name, severity), (begins, ends) in spans.items():
            if name in targets and not ('severity="warning"' in rule["target_matchers"] and severity == "critical"):
                if any(b >= begins or e <= ends for b, e in first):
                    errors.append(f"helm-values-alertmanager.yaml: {name} is muted by {', '.join(sources)}, whose `for` has to be shorter and `keep_firing_for` longer")
    where = catalogue.relative_to(ROOT)
    text = catalogue.read_text() if catalogue.exists() else ""
    table = text[text.find("## The rules of the platform"):text.find("### Sources")]
    listed: dict[str, tuple[str, str]] = {}
    for name, wait, level in re.findall(r"(?m)^\| `(\w+)` \|[^|]*\| ([^|]*) \| ([^|]*) \|", table):
        if name in listed:
            errors.append(f"{where} lists {name} twice")
        listed[name] = (wait, level)
    for name in sorted(seen.keys() ^ listed.keys()):
        errors.append(f"{where}: {name} is {'a rule it does not list' if name in seen else 'no rule'}")
    for name in sorted(seen.keys() & listed.keys()):
        levels = sorted((str(level) for level in seen[name]), reverse=True)
        delays = list(dict.fromkeys(delay[name, level] for level in levels))
        if listed[name] != (said := (" / ".join(delays), " / ".join(levels))):
            errors.append(f"{where}: {name} is there with {' and '.join(listed[name])}, the rule has {' and '.join(said)}")
    return errors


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
        for alerts in sorted(example.glob("terraform/clusters/*/platform/alerts")):
            errors += check_alerts(alerts.parent, example / "ALERTING.md")
    for error in errors:
        print(f"examples: {error}", file=sys.stderr)
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
