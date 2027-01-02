# Alerting

The platform notices its own troubles and sends a notification. Where it sends them is a stand-in for now: they are written to the logs, and
[Telegram](#telegram) or anything else Alertmanager knows takes its place with a few lines. Files named here without a path are in
`terraform/clusters/lab-a/platform/`.

- [How it works](#how-it-works)
- [What is sent, and where](#what-is-sent-and-where)
- [Silences and planned work](#silences-and-planned-work)
- [Rules of your own](#rules-of-your-own)
- [The rules of the platform](#the-rules-of-the-platform), what each means and where it comes from
- [What it does not notice](#what-it-does-not-notice)
- [Telegram](#telegram)
- [Replicas](#replicas)

## How it works

```text
metrics ─► vmagent ─► VictoriaMetrics ◄─ rules ask ─ vmalert ─► Alertmanager ─► Alloy ─► Loki, {job="alertmanager"}
                             ▲                          │            ▲                (later also a chat)
                             └── state of every alert ──┘            └── Grafana: what fires, silences
```

vmalert asks every rule each 20 seconds. What is true for long enough becomes an alert and goes to Alertmanager, which groups alerts, holds back
what another one explains, and sends the rest. Both keep their state on a volume or in the metrics: a restart neither forgets an alert nor sends
it twice. After its own start Alertmanager waits for 90 seconds until it has heard of every alert again.

| What | Where it is written | Who puts it on the cluster |
|---|---|---|
| The operator of VictoriaMetrics and its CRDs | `helm-victoria-metrics.tf`, its own chart | OpenTofu |
| vmalert, Alertmanager and its routes: a `VMAlert` and a `VMAlertmanager` | `helm-vmalert.tf`, `helm-alertmanager.tf` and the values next to them | OpenTofu; the operator makes the Pods |
| The rules of the platform: one `VMRule` for each file | `alerts/platform/`, by `helm-alerts.tf` | OpenTofu |
| **Your rules on the cluster** | `alerts/custom/`, by `helm-alerts.tf` | OpenTofu |
| **The rules of an application** | a `VMRule` in its chart, in its namespace | Argo CD |

Grafana shows all of it under Alerting, with its own login: the rules, what fires, the silences. Nothing else reaches Alertmanager, which knows
no login. The rules are read-only there. Grafana can alert by itself as well, and that is left on for your experiments: the rules of the platform do not
live in it, because they have to work while Grafana or its database is away.

## What is sent, and where

Every rule has one of two levels:

| | `critical` | `warning` |
|---|---|---|
| Means | act now: something does not work, or is about to stop | look at it in working hours |
| Receiver | `critical` | `warning` |
| Said again while it lasts | every 4 hours | every 24 hours |

The receivers and routes are in `helm-values-alertmanager.yaml`. Both receivers have the same address today: two, so that they can part later. An alert
without `severity`, from a rule of somebody else, goes to `warning`.

- **Grouping.** Alerts of one rule in one namespace are one notification. It is sent 30 seconds after the first of them; what joins later
  follows after 5 minutes.
- **The end** is sent too, 5 to 15 minutes after it: `keep_firing_for` waits whether it is the end or a gap in the metrics.
- **Muting.** One cause is one notification. Where two rules see the same trouble, the one that says more mutes the other:

| This one | Mutes | Where both have the same |
|---|---|---|
| any rule at `critical` | the same rule at `warning` | object |
| `NodeNotReady` | every `warning` | node |
| `NodeNotReady` | `warning` of `ApiServerDown`, `CephOsdDown`, `CephMonitorOutOfQuorum`, `CephHealthWarning` | |
| `MetricsJobMissing` | `CephMetricsMissing` | |
| `PodCrashLooping`, `PodNotReady` | `TargetDown` | Pod |
| `PodCrashLooping`, `PodNotReady` | `DeploymentReplicasMissing`, `StatefulSetReplicasMissing`, `DaemonSetPodsMissing` | namespace |
| `ContainerOutOfMemory` | `NodeOutOfMemoryKill` | node |
| `OpenBaoSealed` | `SecretStoreNotReady`, `SecretNotSynced` | |
| `OpenBaoSealed` | `PodNotReady` | Pod |
| `CephOsdDown`, `CephMonitorOutOfQuorum`, `CephFilling` | `CephHealthWarning` | |
| `CephOsdDown` | `PodNotReady` in `rook-ceph` | |

What is muted is still listed in Grafana.

**The history** of everything sent is in Grafana, Explore, data source `loki`; each line is one notification with all its alerts:

```logql
{job="alertmanager"} | json | line_format "{{.receiver}} {{.status}} {{.commonLabels_alertname}} {{.commonAnnotations_summary}}"
```

## Silences and planned work

A silence is set in Grafana: Alerting, Silences, Alertmanager `alertmanager`. It names labels, such as `node` or `namespace`, and an end. Silences survive a
restart.

An upgrade of the workers (`make cluster`) needs none: while all four were replaced one after another on the test host, in half an hour, no alert fired.
What is taken away for longer does: a silence on `node` for a node that is switched off, on `namespace` for an application that is rebuilt. Switching a node
off without one sends a single notification, `NodeNotReady`, and not one for each Pod, disk and monitor of Ceph that was on it.

## Rules of your own

A rule on the cluster, or on what belongs to no single application, goes into a file in `alerts/custom/`. The format is that of Prometheus: what you find
elsewhere can be pasted as it is. `make platform` puts it on the cluster; no other file changes. An update of this example never writes there.
[alerts/custom/README.md](terraform/clusters/lab-a/platform/alerts/custom/README.md) has an example.

**A rule of the platform that does not suit you**: put its name into `alerts_disabled` in `terraform.tfvars`, and your version of it into `alerts/custom/`.
Leave the files in `alerts/platform/` as they are; then a new version of the example can replace them. The name takes both levels of a rule out. A name
that is no rule stops `make platform`, and so does a rule with a mistake in it.

A rule with a mistake is refused when it comes, whoever brings it. One that slips in while the operator is away spoils no other: `AlertRuleErrors` names it.

**An application** brings its rules with it: a `VMRule` in its chart. vmalert takes those of every namespace. It needs metrics first
([README, Who may talk to whom](README.md#who-may-talk-to-whom)):

```yaml
apiVersion: operator.victoriametrics.com/v1beta1
kind: VMRule
metadata:
  name: shop
spec:
  groups:
    - name: shop
      rules:
        - alert: ShopOrdersFailing
          expr: |
            sum by (namespace) (rate(shop_orders_total{result="error"}[5m])) / sum by (namespace) (rate(shop_orders_total[5m])) > 0.05
            and sum by (namespace) (increase(shop_orders_total{result="error"}[5m])) > 15
          for: 10m
          keep_firing_for: 5m
          labels:
            severity: warning
          annotations:
            summary: "{{ $value | humanizePercentage }} of the orders fail"
            description: "kubectl -n {{ $labels.namespace }} logs deploy/shop --tail=50"
```

### How to write one that stays quiet

The rules of the platform keep to this, and `make check` of k8s-lab holds them to part of it:

1. **Ask first, write then.** Run the expression in Grafana. On a healthy cluster it is empty, and what stands left of the comparison is not.
2. **The labels name the object**, not who reports it: say them with `by (…)`. cert-manager, External Secrets and Ceph's manager put their own Pod and
   node on everything. When that Pod moves, every such alert would end and start again. An object's namespace belongs into `namespace`.
3. **A rule on a Pod has the Pod's `node`**, from `kube_pod_info`, as in `alerts/platform/workloads.yaml`: a node that is away then mutes it.
4. **Counters**: a window of 5 minutes, and a `for` of at least twice that. One burst is no alert.
5. **A share of errors** needs a number of them too: one failed request of two is 50 %.
6. **`keep_firing_for`, always, 5 minutes or more.** No metrics means "not true": without it a restart of vmagent ends the alert, and it starts anew.
7. **Two levels** are two rules with one name. Their labels have to be in `equal` of the first inhibition in `helm-values-alertmanager.yaml`.
8. **A rule that mutes another one begins before it and ends after it**: its `for` is shorter, its `keep_firing_for` longer. Otherwise the other one is sent
   in the gap.

## The rules of the platform

53 rules, in `alerts/platform/`. On a healthy cluster none of them fires. "Level" and "For" have two values where a rule has two levels. The text of each
alert says what to do first.

None is a copy. Every one has its own labels, threshold, delay and text, and the last column says where it started:

- **a name in a source**: the rule of that source, adapted; what differs is said where it is more than that;
- **idea**: what to watch is from there, the expression is ours, because its metrics are not here or its licence does not fit ([Sources](#sources));
- **own**: we found no counterpart.

### Collecting and alerting, `alerting.yaml`

| Rule | When | For | Level | Where it comes from |
|---|---|---|---|---|
| `TargetDown` | vmagent gets no metrics from a target | 25m | warning | `TargetDown`, kube-prometheus; there by the share of a job, here by target, and later than the rules on Pods |
| `MetricsJobMissing` | one of the eight scrape jobs has no target at all; with all of them missing vmagent is away, or cannot write | 10m | critical | idea: `KubeAPIDown` and its like, kubernetes-mixin; one alert for all jobs |
| `AlertRuleErrors` | a rule cannot be evaluated | 10m | warning | `AlertingRulesError`, VictoriaMetrics |
| `AlertsNotSent` | vmalert does not reach an Alertmanager | 10m | critical | `AlertmanagerErrors`, VictoriaMetrics; there a warning |
| `NotificationsFailing` | Alertmanager cannot deliver, for more than one try of five minutes | 15m | critical | `AlertmanagerClusterFailedToSendAlerts`, kube-prometheus; any failure, not a share |
| `MonitoringConfigNotLoaded` | vmagent, vmalert or Alertmanager goes on with an old configuration | 10m | warning | `AlertmanagerFailedReload`, kube-prometheus, and `ConfigurationReloadFailure`, VictoriaMetrics, as one |

When delivery fails altogether, `AlertsNotSent` and `NotificationsFailing` are seen in Grafana only.

### Nodes, `nodes.yaml`

| Rule | When | For | Level | Where it comes from |
|---|---|---|---|---|
| `NodeNotReady` | the kubelet does not report, or cannot run Pods | 5m | critical | `KubeNodeNotReady`, kube-prometheus; there a warning after 15m |
| `NodeDiskFilling` | less than 25 % / 15 % of `/` is free | 15m / 5m | warning / critical | `NodeFilesystemAlmostOutOfSpace`, kube-prometheus; there 5 % and 3 %. Here the kubelet removes unused images from 60 % used on and evicts Pods below 15 % free |
| `NodeMemoryLow` | less than 10 % of the memory is available | 15m | warning | `NodeMemoryHighUtilization`, kube-prometheus |
| `NodeOutOfMemoryKill` | the kernel killed a process and no container ended by it | 2m | warning | `Host OOM kill detected`, awesome-prometheus-alerts |
| `NodeClockNotSynchronised` | the kernel says its clock is not synchronised | 15m | warning | `NodeClockNotSynchronising`, kube-prometheus |
| `NodeFilesystemReadOnly` | `/` is read-only | 5m | critical | own: the kernel does it after an error of the disk, and nothing is written from then on |
| `KubeletCertificateExpiring` | the kubelet's certificate ends in less than 14 days | 1h | warning | `KubeletClientCertificateExpiration`, kube-prometheus; there 7 days and 1 day |

### Pods and volumes, `workloads.yaml`

In every namespace, yours too. The delays follow [what mutes what](#what-is-sent-and-where).

| Rule | When | For | Level | Where it comes from |
|---|---|---|---|---|
| `PodCrashLooping` | a container ends again and again | 15m | warning | `KubePodCrashLooping`, kube-prometheus |
| `PodNotReady` | a Pod waits, or runs and is not ready; not those of Jobs, not evicted ones, and not what `PodCrashLooping` tells of | 20m | warning | `KubePodNotReady`, kube-prometheus |
| `ContainerOutOfMemory` | a container was killed for its memory | at once | warning | `Kubernetes Container oom killer`, awesome-prometheus-alerts; there by the count of restarts, which misses the first one of a new Pod |
| `DeploymentReplicasMissing` | fewer Pods are available than asked for, and none of them says why | 25m | warning | `KubeDeploymentReplicasMismatch`, kube-prometheus |
| `StatefulSetReplicasMissing` | the same | 25m | warning | `KubeStatefulSetReplicasMismatch`, kube-prometheus |
| `DaemonSetPodsMissing` | the same | 25m | warning | `KubeDaemonSetRolloutStuck`, kube-prometheus |
| `JobFailed` | a Job has used up its tries; until it is deleted | 5m | warning | `KubeJobFailed`, kube-prometheus |
| `VolumeFilling` | less than 15 % / 5 % of a volume is free | 10m | warning / critical | `KubePersistentVolumeFillingUp`, kube-prometheus; without its forecast, which is wrong after every clean-up |
| `VolumeInodesLow` | less than 5 % of its inodes are free | 10m | warning | `KubePersistentVolumeInodesFillingUp`, kube-prometheus |
| `PersistentVolumeClaimPending` | a claim has no volume | 15m | warning | `Kubernetes PersistentVolumeClaim pending`, awesome-prometheus-alerts |

### Control plane and DNS, `control-plane.yaml`

| Rule | When | For | Level | Where it comes from |
|---|---|---|---|---|
| `ApiServerDown` | fewer API servers answer than there are control-plane nodes / none does | 10m / 2m | warning / critical | `KubeAPIDown`, kube-prometheus; that one knows "none" only, and fires when vmagent restarts |
| `ApiServerErrors` | more than 3 % of the requests end with 5xx | 15m | warning | `Kubernetes API server errors`, awesome-prometheus-alerts |
| `EtcdDatabaseLarge` | the database has 1.5 of the 2 GiB at which etcd stops writing | 15m | warning | idea: `Etcd database quota low space`, awesome-prometheus-alerts; etcd itself is not scraped, the API servers know the size |
| `CoreDnsErrors` | more than 5 % of the answers are `SERVFAIL`, and more than 15 in 5 minutes | 15m | warning | `CoreDNS SERVFAIL Error Rate High`, awesome-prometheus-alerts; there 1 % |

### Ceph, `ceph.yaml`

| Rule | When | For | Level | Where it comes from |
|---|---|---|---|---|
| `CephHealthError` | Ceph reports `HEALTH_ERR` | 5m | critical | idea: `CephHealthError`, ceph-mixin |
| `CephHealthWarning` | Ceph reports `HEALTH_WARN`. The warnings Ceph itself has muted do not count | 30m | warning | idea: `CephHealthWarning`, ceph-mixin |
| `CephOsdDown` | a disk is not in use | 15m | warning | idea: `CephOSDDown`, ceph-mixin |
| `CephMonitorOutOfQuorum` | a monitor is away | 15m | warning | idea: `CephMonDown`, ceph-mixin |
| `CephDataUnavailable` | some data can be neither read nor written | 5m | critical | idea: `CephPGsInactive`, ceph-mixin |
| `CephFilling` | the fullest disk is at 70 % / 80 % | 15m | warning / critical | idea: `CephOSDNearFull`, ceph-mixin, which waits for Ceph's own warning at 85 %. With four disks the loss of one puts 4/3 on each of the others: 70 % becomes 93 %, and at 95 % all writes stop |
| `CephMetricsMissing` | there are no metrics of its health or its disks | 15m | warning | idea: `CephMgrPrometheusModuleInactive`, ceph-mixin |

### Network, `network.yaml`

| Rule | When | For | Level | Where it comes from |
|---|---|---|---|---|
| `MetalLbConfigNotLoaded` | the controller or a speaker has no valid configuration | 10m | warning | `MetalLBStaleConfig` and `MetalLBConfigNotLoaded`, the chart of MetalLB |
| `LoadBalancerWithoutAddress` | a Service of type LoadBalancer has no address | 15m | warning | own, in place of MetalLB's rules on how full a pool is: one that is exactly as large as needed is always full |
| `TraefikServiceErrors` | more than 5 % of the requests to a service end with 5xx, and more than 15 in 5 minutes | 10m | warning | `Traefik high HTTP 5xx error rate service`, awesome-prometheus-alerts |

### Certificates and secrets, `certificates-secrets.yaml`

| Rule | When | For | Level | Where it comes from |
|---|---|---|---|---|
| `CertificateNotReady` | cert-manager has not issued a certificate, or not as asked | 15m | warning | `Cert-Manager certificate not ready`, awesome-prometheus-alerts |
| `CertificateExpiring` | its renewal is an hour late / and it ends in less than 3 days | 1h / 10m | warning / critical | `Cert-Manager certificate renewal overdue` and `certificate expiry (< 3 days)`, awesome-prometheus-alerts; a certificate that lives a week is no alert |
| `OpenBaoSealed` | OpenBao gives out no secret | 5m | critical | `Vault sealed`, awesome-prometheus-alerts; OpenBao reports it twice, once always as sealed |
| `SecretNotSynced` | an ExternalSecret is not up to date | 15m | warning | `External Secrets ExternalSecret not ready`, awesome-prometheus-alerts |
| `SecretStoreNotReady` | External Secrets cannot log in to OpenBao | 15m | warning | `External Secrets ClusterSecretStore not ready`, awesome-prometheus-alerts |

### Argo CD and PostgreSQL, `applications.yaml`

Of every application in Argo CD and every database of CloudNativePG whose Pods are scraped.

| Rule | When | For | Level | Where it comes from |
|---|---|---|---|---|
| `ArgoAppNotSynced` | the cluster does not have what Git says | 30m | warning | `ArgoCdAppOutOfSync`, argo-cd-mixin |
| `ArgoAppUnhealthy` | an application is degraded or missing; `Suspended` is somebody's wish | 15m | warning | `ArgoCdAppUnhealthy`, argo-cd-mixin |
| `PostgresDown` | PostgreSQL does not answer in a Pod that runs | 5m | critical | `CloudNativePG instance down`, awesome-prometheus-alerts |
| `PostgresConnectionsHigh` | more than 80 % of the connections are in use | 10m | warning | idea: `Postgresql too many connections`, awesome-prometheus-alerts, for another exporter |

### Metrics and logs, `metrics-logs.yaml`

| Rule | When | For | Level | Where it comes from |
|---|---|---|---|---|
| `MetricsStorageReadOnly` | a vmstorage has no room and takes nothing more | 5m | critical | own |
| `MetricsDropped` | vmagent throws metrics away | 10m | critical | `PersistentQueueIsDroppingData` and `RejectedRemoteWriteDataBlocksAreDropped`, VictoriaMetrics |
| `MetricsBufferFilling` | more than half of vmagent's buffer waits to be written | 10m | warning | idea: `PersistentQueueRunsOutOfSpaceIn12Hours`, VictoriaMetrics, without the forecast |
| `LokiErrors` | more than 5 % of the requests to Loki fail, and more than 15 in 5 minutes | 15m | warning | `LokiRequestErrors`, loki-mixin |
| `LokiStorageFailing` | Loki cannot write to its bucket | 15m | warning | own: the only sign of a bucket at its quota; until its volume is full Loki takes logs as if nothing were wrong |
| `LokiRetentionStalled` | Loki has not deleted old logs for a day | 1h | warning | idea: `LokiCompactorHasNotSuccessfullyRunCompaction`, loki-mixin |
| `LogsDropped` | Alloy throws log lines away | 10m | warning | idea: `Promtail dropping log entries`, awesome-prometheus-alerts |

### Sources

| Source | Version | Licence |
|---|---|---|
| [kube-prometheus](https://github.com/prometheus-operator/kube-prometheus/tree/v0.19.0/manifests), which has the rules of kubernetes-mixin, node-mixin and alertmanager-mixin | v0.19.0 | Apache-2.0 |
| [VictoriaMetrics](https://github.com/VictoriaMetrics/VictoriaMetrics/tree/v1.159.0/deployment/docker/rules) | v1.159.0 | Apache-2.0 |
| [MetalLB, its chart](https://github.com/metallb/metallb/blob/v0.16.2/charts/metallb/templates/prometheusrules.yaml) | v0.16.2 | Apache-2.0 |
| [argo-cd-mixin](https://github.com/adinhodovic/argo-cd-mixin/blob/41f39406d2566cec5a4c882cf8ec32a0ef120f8d/prometheus_alerts.yaml) | 41f3940 | Apache-2.0 |
| [loki-mixin](https://github.com/grafana/loki/blob/v3.7.11/production/loki-mixin-compiled/alerts.yaml) | v3.7.11 | Apache-2.0 (`production/` of Loki) |
| [awesome-prometheus-alerts](https://github.com/samber/awesome-prometheus-alerts/blob/afd1cf427676c86165ca7d3da28e21f54b6657fe/_data/rules.yml) by Samuel Berthe and contributors | afd1cf4 | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/); changed as said in the tables above |
| [ceph-mixin](https://github.com/ceph/ceph/tree/main/monitoring/ceph-mixin) | | none of its own, Ceph's is LGPL: no text and no expression was taken, what to watch only |

## What it does not notice

Nothing outside of the cluster watches it. So it cannot tell of these itself:

| What is away | Why nobody hears of it | What helps |
|---|---|---|
| vmagent, or its node | `MetricsJobMissing` tells of it after 10 to 15 minutes, and of nothing else: without metrics no rule is true. What was firing is reported as ended, and again once they are back | the node back, or deleted: then vmagent starts on another one |
| vmselect, or every vmstorage | no rule can be evaluated, not even the one on errors | what fires goes on firing; the rest waits |
| vmalert | nobody evaluates the rules | [two replicas](#replicas) |
| the only Alertmanager | nobody delivers | two replicas; Grafana still lists the alerts |
| Ceph, when it has stopped writing | the metrics are on it | `CephFilling` fires long before |
| the host, its network, the whole cluster | all of this runs on it | a check from outside, which is yours to make |

Left out on purpose:

- **What is normal here.** On a healthy cluster of this example 14 ready-made rules of these sources fired. So: no CPU load, no throttling, no overcommit of
  memory, no "hardly used", no forecasts, no pool that is full.
- **Errors of the operator of VictoriaMetrics.** They say that Pods are not ready, as other rules do. A scrape object it refuses is not among them: its status
  says why, `kubectl get vmpodscrapes,vmservicescrapes -A`.
- **Percentiles of latency**, and what is built on them: the buckets of the histograms of the API servers and kubelets are not stored.
- **Calico, the scheduler, the controller manager and etcd** are not scraped. etcd's size is seen through the API servers.
- **The certificates of the control plane**: Cluster API replaces a control-plane node 60 days before they end.
- **The host and `mgmt-1`**: another cluster, another network.

## Telegram

Make a bot with `@BotFather`, add it to the chat, and keep its token where the other secrets are. All files are in `terraform/clusters/lab-a/platform/`.

1. `helm-values-openbao-config.yaml`, under `secrets`: the namespace gets a place of its own in OpenBao, with nothing made in it.

   ```yaml
     victoria-metrics: {}
   ```

2. `helm-values-namespaces.yaml`, under `victoria-metrics`: the Job that waits for the Secret, and the way out for Alertmanager.

   ```yaml
       secrets-wait: *secrets-wait
       vmalertmanager:
         internet: true      # one more line of what is there
   ```

3. `helm-alertmanager.tf`: the Secret.

   ```hcl
   resource "helm_release" "alertmanager_secrets" {
     name      = "alertmanager-secrets"
     namespace = "victoria-metrics"
     chart     = "${path.module}/charts/app-secrets"

     values = [yamlencode({ secrets = {
       alertmanager-telegram = {
         from = ["telegram-token"]
         data = { token = "{{ .telegram_token }}" }
       }
     } })]

     depends_on = [helm_release.external_secrets, helm_release.openbao_config]
   }
   ```

4. `helm-values-alertmanager.yaml`, under `spec`: the file, and the chats. The webhooks can stay next to them: they are the history.

   ```yaml
         secrets: [alertmanager-telegram]
         configRawYaml: |
           …
           receivers:
             - name: critical
               telegram_configs:
                 - bot_token_file: /etc/vm/secrets/alertmanager-telegram/token
                   chat_id: -1001234567890
                   send_resolved: true
                   message: &message |-
                     {{ range .Alerts }}{{ if eq .Status "firing" }}🔥{{ else }}✅{{ end }} <b>{{ .Labels.alertname }}</b>, {{ .Labels.cluster }}
                     {{ .Annotations.summary }}
                     {{ if eq .Status "firing" }}{{ .Annotations.description }}
                     <a href="{{ .GeneratorURL }}">The query in Grafana</a>
                     {{ end }}
                     {{ end }}
               webhook_configs: …
             - name: warning
               telegram_configs:
                 - bot_token_file: /etc/vm/secrets/alertmanager-telegram/token
                   chat_id: -1009876543210
                   disable_notifications: true
                   message: *message
               webhook_configs: …
   ```

Then the token, and all of it:

```bash
make secret-set APP=victoria-metrics NAME=telegram-token < token
make platform
```

`NotificationsFailing` tells when the chat does not take them. Any other receiver goes the same way: Alertmanager has
[some twenty](https://prometheus.io/docs/alerting/latest/configuration/#receiver-integration-settings).

## Replicas

`alerting_replicas` in `terraform.tfvars` is for vmalert and Alertmanager together. With 2, both are there twice, on different nodes, and a drain
takes one at a time. Each vmalert sends to each Alertmanager by its own address; the two Alertmanagers tell each other what they have sent, so
a notification comes once. Silences are on both. Back to 1, the volume of the second one is deleted. The step from 1 to 2 itself sends once more what
fires at that moment: the new Alertmanager starts before the two know each other.

That alone does not make alerting survive every node. vmagent, vminsert and vmselect are there once: while one of them moves, nothing is collected or
answered, for some 45 seconds when it is drained. When its node fails, the single vmagent waits for its volume until the node is back or deleted, and
`MetricsJobMissing` is what tells of it. For production raise `replicaCount` of `vminsert` and `vmselect` in `helm-values-victoria-metrics.yaml` to 2 first.
