<!--
See CONTRIBUTING.md and doc/development.md ("Done").
-->

## What changes and why

<!-- 1-3 sentences on the why; the diff shows the what. -->

## Test evidence

<!-- The recap lines of the runs: make check, the scenarios of what
changed (doc/development.md, "Done"). -->

```
```

## Checklist

- [ ] `make check` passes.
- [ ] The scenarios of what changed passed ([done](../doc/development.md#done)).
- [ ] Docs of what changed are updated; generated pages regenerated.
- [ ] A change to `k8s_lab_*` variables updates `doc/variable-contract.md` and `tests/playbooks/group_vars/all.yml`.
- [ ] An entry under `## [Unreleased]` at the top of `CHANGELOG.md` (heading created if missing).
- [ ] Kubernetes objects come from Helm charts; a manifest has its reason next to it.
