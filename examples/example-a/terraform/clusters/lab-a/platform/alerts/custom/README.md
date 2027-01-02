# Your rules

Every `*.yaml` here becomes a `VMRule` named `custom-<file>`; `make platform` puts it on the cluster. Updates of the example leave this directory alone.

The format is that of Prometheus, so a rule from elsewhere can be pasted as it is. `cluster.yaml`, for example:

```yaml
groups:
  - name: cluster
    rules:
      - alert: NamespaceWithoutMemoryLimit
        expr: |
          count by (namespace) (
            kube_pod_container_info{namespace=~"shop|blog"}
            unless on (namespace, pod, container) kube_pod_container_resource_limits{resource="memory"}
          ) > 0
        for: 30m
        keep_firing_for: 5m
        labels:
          severity: warning      # or critical: which receiver gets it
        annotations:
          summary: "{{ $labels.namespace }}: {{ $value }} containers have no limit of memory"
          description: "kubectl -n {{ $labels.namespace }} get pods -o yaml | grep -A5 resources"
```

Run the expression in Grafana before you write it down: it should be empty now, and the part left of the comparison should not.

- A rule of `../platform/` that does not suit you: its name into `alerts_disabled` in `terraform.tfvars`, your version of it here.
- A rule of one application belongs into its chart, as a `VMRule` of its own.
- How to write a rule that stays quiet, and what every rule of the platform means: `ALERTING.md` of the example.
