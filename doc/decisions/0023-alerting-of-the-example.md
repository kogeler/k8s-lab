# 0023. The example's platform alerts by vmalert and Alertmanager, with rules chosen one by one

<!-- run in examples/example-a -->

Status: Accepted, 2027-01-02

## Context

The platform of `examples/example-a` collected metrics and logs, and told nobody when something broke. The operator of VictoriaMetrics was
there already. Ready-made collections of rules exist for every part of it: on a healthy cluster of this example 14 of their rules fired.
Whoever gets such alerts stops reading them. Whoever builds on the example needs a place for rules of their own that an update does not touch.

## Decision

- **vmalert evaluates, Alertmanager delivers**, both made by the operator from one object each. Grafana shows alerts, rules and silences, and takes no part: its
  own alerting depends on Grafana and its database, which are among what is watched.
- **The rules are chosen, not installed as a collection.** Each was run against a healthy cluster first, and the important ones against a real failure.
  Two levels, `critical` and `warning`. `examples/example-a/ALERTING.md` names the source of every rule, or says that it is our own.
- **The rules are files in the format of Prometheus**, `alerts/platform/` for ours and `alerts/custom/` for the owner's; OpenTofu makes a `VMRule` of each.
  One of ours is switched off by its name. An application brings a `VMRule` in its chart.
- **One cause is one notification**: what another alert explains is muted in Alertmanager, and the rule that explains fires first.
- **The receiver is a stand-in**: Alertmanager's webhook writes to Loki through Alloy. Delivery, grouping and repetition are real, nothing leaves the
  cluster, no new service is needed, and the history of notifications stays useful once a chat is added.
- **One replica of each, and one variable for more.** vmalert sends to every Alertmanager by its own address.
- **No rule is copied from ceph-mixin**: it has no licence of its own, and Ceph's is LGPL. What to watch is from there, expressions and texts are ours.
- **Nothing outside watches the cluster**, and there is no heartbeat for somebody who would.

## Consequences

- What the cluster cannot tell of itself stays unseen: its metrics store, its only vmalert, the whole host. `ALERTING.md` lists it.
- A new version of a source does not reach the rules by itself. They are compared by hand when a component changes its major version.
- The operator takes a field it does not know without a word, as its CRDs have no schema for it. `tests/examples/verify.py` looks at what came of the objects,
  and `make check` at the fields of the rules.
- A `VMRule` of any namespace is evaluated, and one in a namespace that had none replaces the Pod of vmalert. Its alerts go on.
- vmagent scrapes MetalLB as well, with its token and without checking the certificate, as it does with the kubelets.
