# Example A: one server, virtual machines, Ceph

A deployment repository for one bare-metal server, complete: Ansible for the host and
`mgmt-1`, OpenTofu for a workload cluster, with its state encrypted. It runs as it is on the test host of k8s-lab
(`make example-up` at the root of that repository); for a server of your own, copy the
directory into a repository of its own and change what the last two sections name.

| | Nodes | Each (limits) |
|---|---|---|
| `mgmt-1` | 1 control plane, 2 workers: LXC containers, Calico | 2 CPUs, 4 GiB, disk 15 GiB |
| `lab-a`, control plane | 3 virtual machines, Calico | 2 CPUs, 4 GiB, disk 20 GiB |
| `lab-a`, workers | 4 virtual machines, each with a Ceph OSD on an SSD of its own; monitors on 3 | 4 CPUs, 8 GiB, disk 40 GiB |

The limits add up to 56 GiB. While the one control plane of `mgmt-1` is away `lab-a` works on and only changes
of clusters wait; `lab-a` has three of its own. Containers take what they use, and the virtual machines give
memory they free back to the host. Of the workers' 32 GiB Ceph reserves 14 and [the platform](#the-platform) 6, about 11 are left for
applications; no less than 5 GiB of each worker's 8 were free with both running. For some hundreds of Pods give each worker 12 to 16 GiB
(`memory_gib`), or more workers: a node runs 110 Pods at most, those of the platform included. Pods talk over direct routes. From outside
`lab-a` is reached by the IPv6 addresses of MetalLB, for what is public, and by one port of the host, for what is
not ([The platform](#the-platform)).

```text
Makefile                     every command below
.tool-versions               programs on the runner; .tool-paths (not in Git): where they are installed
ansible/                     the host and mgmt-1
  inventory/hosts.yml        how to reach the host
  inventory/group_vars/all.yml   everything about the host, the networks and mgmt-1
  playbooks/management.yml   makes and upgrades; playbooks/destroy.yml removes
terraform/clusters/lab-a/    the workload cluster: cluster/, then addons/, then platform/
openbao.sh                   what the targets for secrets run
credentials/                 kubeconfigs, the CA to import, the handoff to OpenTofu, snapshots of etcd and OpenBao (not in Git)
```

## The host, before the first run

Yours to prepare; the roles check it and change none of it but a listener of LXD on a single
address, which becomes one on every address. The full list is in `doc/deploy.md` of k8s-lab.

- LXD 6.10.4 or later from the snap (`6/candidate` while `6/stable` is older), using the host's LVM
  (`snap set lxd lvm.external=true && systemctl reload snap.lxd.daemon`); `/dev/kvm`.
- The bridge `br-ext`: the external network with its IPv6 router advertisements behind one of
  its ports, no address of the host on it, `MulticastSnooping=no`.
- One LVM volume group, `vg-lab`, on four SSDs, with one volume for Ceph on each and the rest free for the pool of the nodes'
  disks ([below](#disks)). The pool the playbook makes itself.
- `IPv6AcceptRA=yes` on the interface of the default route when its IPv6 route comes from
  router advertisements: the role turns forwarding on, and the kernel then ignores them.
- A firewall: LXD's port and the API servers (20000–29999, 16443 during the first run) for the
  runner only; port 10443 for the LAN and the VPN only, by their addresses; the bridges `lab-mgmt`, `lab-a` and
  `br-ext` may forward.

### Disks

One volume group on four SSDs of one size, each with two parts:

| On each SSD | In `vg-lab` |
|---|---|
| 201 GiB, left free | a quarter of the node pool `lxd-nodes`, a RAID 10 of up to 400 GiB: made and extended by the playbook |
| 100 GiB or more | one logical volume, `ceph-a` to `ceph-d`, handed to one worker of `lab-a` as a raw disk: made by you |

```bash
vgcreate vg-lab /dev/disk/by-id/nvme-SSD-{1,2,3,4}
lvcreate --size 500G --name ceph-a vg-lab /dev/disk/by-id/nvme-SSD-1     # b, c, d likewise, on 2, 3, 4
```

A virtual machine cannot see what its disks are: `media` of `lxd_pool` and `host_disk_media` of each worker group say it, `ssd`
here. The pool carries etcd of every cluster, which waits for each write: it belongs on SSDs.

Ceph's volumes are linear and pinned to an SSD, never mirrored: Ceph keeps three copies on three SSDs by itself.
All four are of one size.

**`max_size_gib` is a ceiling, not consumption.** The pool starts with 100 GiB, 50 on each SSD, and grows
while the nodes fill their disks. But the room for 400, 200 on each, must stay free: the pool gets what the
nodes are promised, or a full disk would stop etcd of every cluster at once. A cluster counts with

```text
(control plane + 1) × its disk  +  for each worker group (count + 1) × its disk  +  5 for the load balancer
```

where the one more is the node a rolling update adds; a group with a `host_disk` adds none, since its old
node goes first.

| | GiB |
|---|---|
| `lab-a` | 4 × 40 + (3 + 1) × 20 + 5 = 245 |
| `mgmt-1` | (1 + 1) × 15 + (2 + 1) × 15 + 5 = 80 |
| images | 20 |
| **together** | **345 of 400** |

`tofu plan` refuses a cluster, more nodes or larger disks that do not fit. A small test cluster of
three control-plane nodes and two workers with disks of 15 takes 4 × 15 + 3 × 15 + 5 = 110: for it raise
`max_size_gib` to 460 first, if the SSDs have the room, and run `make host`.

A worker of 40 GiB holds the system (4), the images of Kubernetes, Calico and Rook (4), about 40 images of
applications (16) and logs, `emptyDir` volumes and a Ceph monitor (4), and stays below the 60 % at which
a storage node starts to delete unused images. `k8s-lab-pool status` on the host shows what the clusters use.

When an SSD fails the pool runs on with its other copy, and so does Ceph, with one storage node less. What to do is in
`doc/runbooks/host-and-lxd.md` (the pool) and `doc/runbooks/ceph.md` (the storage node) of k8s-lab. No node is created and the pool does
not grow until the failed disk has left the group.

On the runner: the programs of `.tool-versions` and the Python of k8s-lab's `.python-version`, installed anywhere, `git`, `curl`, `openssl`. Their full
paths go into `.tool-paths` (k8s-lab's `.tool-paths.example` shows how): that of k8s-lab as long as this directory is in it, one here in a repository
of its own. Every target takes them from there and not from the `PATH` of your shell, stops when a version is another one, and makes the
Python environment with Ansible itself. So each command below is plain `make`.

## Run

```bash
make deps      # collections and charts
make check     # syntax and types
make host      # LXD objects, mgmt-1: 15–20 minutes
export TF_VAR_state_passphrase=…   # encrypts the state: see "The state"
make cluster   # lab-a's machines
make addons    # Calico, MetalLB, Ceph and their checks
export TF_VAR_openbao_unseal_key=…   # the one secret of the platform: see "The secrets"
make platform  # ingress, certificates, OpenBao, Argo CD, metrics, logs, alerts, Grafana
kubectl --kubeconfig credentials/lab-a.kubeconfig get nodes
```

Any of them again changes nothing. A change is made in the files and applied with the same
commands; an upgrade is another version, one minor at a time: `k8s_lab_kubernetes_version` and
`make host` for `mgmt-1` first, then `kubernetes_version` in `cluster/terraform.tfvars` and `make cluster
addons`. The upgrade gate checks the cluster before and after and cannot be skipped. Runbooks:
`doc/runbooks/` of k8s-lab.

`make destroy-cluster CLUSTER=lab-a CONFIRM=lab-a` removes one workload cluster with its data and
touches nothing else. Ceph's volumes keep their old label: empty them before the same cluster is made again, or Ceph takes none of
them and `make addons` waits in vain (`doc/runbooks/ceph.md`, "Before a new cluster on the same disks"). `make destroy CLUSTER=lab-a CONFIRM=k8s-lab` removes it, then `mgmt-1`, every
object in LXD, the node pool and the data on Ceph's volumes; it refuses, before it deletes anything, while
there is another workload cluster. Neither has a default. The volume group and your volumes stay.

## The platform

`make platform` puts on the cluster what services need and what shows how they are. All of it is OpenTofu's, one file per service in
`terraform/clusters/lab-a/platform/`; applications are Argo CD's.

| Part | Replicas | Reached |
|---|---|---|
| Traefik `external` | 2 | a public IPv6 address of MetalLB, 443, and 80, which redirects |
| Traefik `internal` | 2 | port 10443 of the host |
| Grafana, with metrics, logs and alerts as data sources | 2 | `https://grafana.infra.lab.arpa:10443` |
| Argo CD | 1 | `https://argocd.infra.lab.arpa:10443` |
| cert-manager with a CA of the cluster's own | 1 | inside |
| OpenBao, which makes and keeps every password; External Secrets | 1; 1 | inside, by External Secrets only |
| CloudNativePG, and one PostgreSQL for Grafana | 1 | inside, by Grafana only |
| VictoriaMetrics by its operator: storage, insert and select, vmagent; the operator | 3, 1 and 1, 1; 1 | inside, by Grafana only |
| [Alerting](#alerts): vmalert with the rules, Alertmanager | 1 and 1 | inside, by Grafana only |
| kube-state-metrics; node-exporter | 1; every node | inside |
| Loki, in one process, its data in a bucket of Ceph | 1 | inside, by Grafana only |
| Alloy: logs of all Pods; events of Kubernetes | every node; 1 | inside |

Not there: dashboards, single sign-on, backups of the database.

Whoever does not want it deletes `terraform/clusters/lab-a/platform/` and `ingress_proxy` in `cluster/terraform.tfvars`; on a live
cluster `tofu -chdir=terraform/clusters/lab-a/platform destroy` first ([what that removes](#what-a-removal-takes)).

### Internal and public services

Grafana and Argo CD open from the LAN, and from outside through your VPN into it, with the internet down as well:

```text
browser ─► host:10443 ─► LXD, on lab-a's load balancer ─► 10.91.0.200:10443, Traefik `internal` ─► the service
```

LXD listens on the port and opens a connection of its own inside the cluster's network: nothing is routed there,
and the clusters stay isolated. It is `ingress_proxy` in `cluster/terraform.tfvars`; the port is any that is free on
the host, the same in `platform/terraform.tfvars`, and part of every address. It listens on every IPv4 address of the host, so **the
host's firewall decides who sees the login pages**.

**A service of yours** needs an Ingress, and no `tls`:

- `ingressClassName: internal` and the host `<name>.infra.lab.arpa`: for the LAN and the VPN, with the certificate that is there already;
- `ingressClassName: external` and a public name: for the internet, on the address
  `kubectl -n traefik-external get service traefik` shows. Its certificate is yours to bring: an issuer of cert-manager
  for your public name and `internet: true` for its controller in `helm-values-namespaces.yaml`; until then Traefik answers with one nobody trusts.

No class is the default: an Ingress without one is served by nobody. The two know nothing of each other's objects, and Argo CD and Grafana
let in the internal one only, whatever an Ingress says. A Service of type LoadBalancer with IPv6 is public at once, without any Traefik: leave
the type at ClusterIP.

### The names

They are in no DNS. A browser of its own for them, with a profile of its own, needs one rule; `192.0.2.10` is the host:

```bash
chromium --user-data-dir="$HOME/.config/chromium-infra" --host-resolver-rules="MAP *.infra.lab.arpa 192.0.2.10"
```

Other programs take a line of `/etc/hosts` for each name: `192.0.2.10 argocd.infra.lab.arpa grafana.infra.lab.arpa`. For the `argocd`
CLI: `argocd login argocd.infra.lab.arpa:10443 --grpc-web --server-crt credentials/lab-a-ca.crt`.

### The CA

It is `credentials/lab-a-ca.crt`; import it once as an authority for websites. For Chromium on Linux
(package `libnss3-tools`; the database is `~/.local/share/pki/nssdb` if there is no `~/.pki/nssdb`):

```bash
certutil -d sql:$HOME/.pki/nssdb -A -t "C,," -n lab-a -i credentials/lab-a-ca.crt
```

It can speak for `infra.lab.arpa` and names inside the cluster only. It lives ten years; its key is a Secret in the namespace
`cert-manager` and leaves with the platform. A Pod that wants TLS for itself asks for a Certificate of the ClusterIssuer
`internal-ca` for `<service>.<namespace>.svc`, and its clients trust `ca.crt` of that Secret, as Grafana does with its database.

### The secrets

One secret of the platform is yours: the key [OpenBao](https://openbao.org/) unseals itself with. Every password and key below is made inside
OpenBao, once, at the first `make platform`, and reaches the applications as Kubernetes Secrets through External Secrets. None of them is in
Git, in an input, in the state, in a Helm release or in a log.

```bash
export TF_VAR_openbao_unseal_key=…    # once: openssl rand -base64 32
make platform
make secret-show APP=argocd NAME=admin-password     # and APP=grafana: both logins are `admin`
```

**Keep a copy of the key away from the runner**, as with the state's passphrase, and from the same place hand it over. Without it OpenBao starts
in no other cluster, and no snapshot of it opens. `make platform` stops when the key in the environment is not the one in the cluster.

| `APP` | `NAME` | After `make secret-rotate APP=… NAME=…` |
|---|---|---|
| `argocd` | `admin-password` | nothing to do; every session ends |
| `argocd` | `server-secretkey` | nothing to do; every session ends, and every token of an account |
| `argocd` | `redis-password` | `kubectl -n argocd rollout restart deployment argocd-redis argocd-server argocd-repo-server` and `statefulset argocd-application-controller` |
| `grafana` | `admin-password` | the command below: Grafana reads it once, when its database is made |
| `grafana` | `db-password` | `kubectl -n grafana rollout restart deployment grafana`; the database takes it by itself |
| `grafana` | `secret-key` | refused: with another one Grafana cannot read what it has encrypted in its database |

```bash
make -s secret-show APP=grafana NAME=admin-password | kubectl -n grafana exec -i deploy/grafana -c grafana -- \
  grafana cli --homepath /usr/share/grafana --config /etc/grafana/grafana.ini admin reset-admin-password --password-from-stdin
```

Without `--config` it says it succeeded, and has changed an empty database of its own. A password changed in Argo CD itself does not last: the
one of OpenBao comes back.

**A service of yours** gets its secrets the same way: a line for each in `helm-values-openbao-config.yaml`, a release of `charts/app-secrets` in its
file, as in `helm-grafana.tf`, and `secrets-wait` for its namespace in `helm-values-namespaces.yaml`. A value somebody else has issued, the
token of a Git server for example, goes in with `make secret-set APP=<namespace> NAME=<name> < file`, before the release that reads it.

**An application of Argo CD** gets them so too. What to generate stays here: a line for its namespace in `helm-values-openbao-config.yaml`, then
`make platform`. The rest is in the Application, and Git knows only names:

```yaml
# helm-values-openbao-config.yaml: secrets
  shop:
    api-token: 48
```

```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: shop
  namespace: argocd
  finalizers: [resources-finalizer.argocd.argoproj.io]
spec:
  project: infra
  destination: {server: https://kubernetes.default.svc, namespace: shop}
  sources:
    # The Secret `shop` of the namespace, from kv/shop/ in OpenBao.
    - repoURL: https://github.com/kogeler/k8s-lab.git      # or your repository, with the path there
      targetRevision: <release tag>
      path: examples/example-a/terraform/clusters/lab-a/platform/charts/app-secrets
      helm:
        valuesObject:
          secrets:
            shop:
              from: [api-token]
              data: {token: "{{ .api_token }}"}
    # The application, which takes it by its name.
    - repoURL: https://stefanprodan.github.io/podinfo
      chart: podinfo
      targetRevision: 7.1.0
      helm:
        valuesObject:
          extraEnvs:
            - name: API_TOKEN
              valueFrom: {secretKeyRef: {name: shop, key: token}}
  syncPolicy:
    automated: {}
    syncOptions: [CreateNamespace=true]
```

The Pod waits until its Secret is there. After `make secret-rotate APP=shop NAME=api-token` restart what reads it as a variable:
`kubectl -n shop rollout restart deployment shop-podinfo`. Without the Application the Secret goes; the value stays in OpenBao.

`make platform`, `secret-rotate` and `secret-set` end with a snapshot of OpenBao in `credentials/backup/<cluster>/`; `make openbao-snapshot`
makes one at any time, and has to after a change made in another way. **When OpenBao has lost its volume, restore a snapshot before anything else**:
one that starts empty would make new secrets, and `secret-key` with them. That, another unseal key and access without Kubernetes are in
`doc/runbooks/openbao.md` of k8s-lab.

While OpenBao is away everything runs on with the Secrets it has. What this protects from is a stolen disk, a snapshot, the
repository and the state. It does not protect from who administers the cluster: the unseal key is a Secret in it, and so in its etcd snapshots;
the node OpenBao runs on and External Secrets, which writes Secrets, can read it as well. Whoever has the password of Argo CD has a shell in every Pod it
deploys: its web terminal is on (`exec.enabled` in `helm-values-argocd.yaml`).

### Who may talk to whom

Every namespace of the platform is closed in both directions but for DNS. What is open is one list,
`platform/helm-values-namespaces.yaml`; a workload you add to one of these namespaces has no network until it is there. The same holds for what
leaves the cluster: only Argo CD's repository server reaches the internet.

**Metrics of a service of yours**: vmagent scrapes every Pod with the annotations `prometheus.io/scrape: "true"` and `prometheus.io/port`, and
whatever a `VMPodScrape`, `VMServiceScrape` or another scrape object of VictoriaMetrics' operator names, in any namespace. One of the two, or every
value comes twice. A scrape object may not name a file, such as a token, on vmagent's disk. If the namespace is closed, let vmagent in.

### Alerts

53 rules watch the nodes, the Pods of every namespace, the control plane, Ceph, and each part of the platform. On a healthy cluster none of them fires.
What they find is grouped and sent by Alertmanager, for now into the logs: `{job="alertmanager"}` in Grafana, Explore. What fires, the rules and the silences are
in Grafana under Alerting.

**Your rules** for the cluster are files in `platform/alerts/custom/`; `alerts_disabled` in `platform/terraform.tfvars` switches one of ours off. **An application**
brings a `VMRule` in its chart. [ALERTING.md](ALERTING.md) has all of it: what each rule means and where it comes from, how to write one that stays quiet,
Telegram, a second replica.

### Volumes

`storage` in `platform/terraform.tfvars` has every size and how long metrics and logs are kept, a month each. What it adds up to has to
fit into Ceph, which holds a third of its disks: four volumes of 100 GiB make 126 GiB, and the example's sizes add up to 88.
Ceph stops all writes when one of its disks is at 95 %; the alert `CephFilling` comes at 70 % and 80 %.

On the test host this cluster stored about 10000 values a second, two copies of 5000, at about one byte each: 5 to 9 GiB on each of the three
volumes in a month. What your applications add comes on top, so look at them after the first week.

A volume grows, and never shrinks. The database, vmstorage, the buffer of vmagent and Alertmanager take the new size with `make platform`. The volume of
Loki belongs to a StatefulSet, whose template cannot change; grow it first, then let the next apply make it again. Loki restarts once:

```bash
kubectl -n loki patch pvc storage-loki-0 -p '{"spec":{"resources":{"requests":{"storage":"20Gi"}}}}'
kubectl -n loki delete statefulset loki --cascade=orphan
make platform      # with logs_buffer = "20Gi"
```

The bucket's quota is `logs`. At the quota Loki cannot write: it keeps what comes on its volume, then refuses it.

### What an upgrade of the nodes does to it

All workers are replaced one after another, and all of them take no new Pods from the start: what is on the first one waits until its
successor is there. Asked once a second while all four were replaced, on the test host:

| | Away |
|---|---|
| both Traefiks | never: 2400 requests each, every one answered |
| Grafana | once for 2 minutes, while its database moved; two instances of the database would avoid it |
| Argo CD | 28 seconds; what it has deployed runs on |
| metrics in Grafana, logs in Grafana | up to 75 and 58 seconds more |
| collection | no log line lost, no gap in the metrics above 45 seconds |

OpenBao, drained from its node, was back on another one after 28 seconds; nothing waits for it meanwhile. It takes longer where the new node has to download its images over a slow line. After a restart of the whole host everything came back by itself in
5 minutes.

### What a removal takes

`tofu -chdir=terraform/clusters/lab-a/platform destroy`, and `make destroy-cluster` before the cluster goes, delete the namespaces of the platform
with everything in them: metrics, logs, Grafana's database, OpenBao with every password, the CA. **Delete Argo CD's Applications first**: while one
of them waits for its finalizer, the namespace `argocd` does not go. A platform made again has a new CA to import. The
definitions of kinds (CRDs) of cert-manager, External Secrets, Argo CD, CloudNativePG and VictoriaMetrics stay, those of Traefik go.

## The state

OpenTofu writes down what it has made in a state file next to each root; that of `addons` holds the
cluster's admin kubeconfig, that of `platform` the way into the cluster. All, and saved plans, are encrypted (`encryption.tofu`) with a passphrase of 16
characters or more from the environment, `TF_VAR_state_passphrase`. `cluster`, `addons`, `platform`, `destroy-cluster` and
`destroy` need it and stop without it. **Without the passphrase the state is lost**: keep a copy away from
the runner (`openssl rand -base64 32` makes one).

A secret manager can hand it over for one command, for example [SOPS](https://getsops.io/) from an encrypted
file, which may be in Git:

```bash
sops exec-env secrets.env 'make cluster addons'
```

`credentials/` is not encrypted: keep it on an encrypted disk. Another passphrase, and other ways to keep it:
`doc/runbooks/state-encryption.md` of k8s-lab.

## Your server

Every address in the example is from a range for documentation. Replace:

1. `ansible/inventory/hosts.yml`: the host's address and user.
2. `ansible/inventory/group_vars/all.yml`: `k8s_lab_lxd_host_address`, `lxd_bridge_name`,
   `lxd_pool`, `lxd_disk_sources`, `management_cluster_metallb_vip_range_v6`; the internal
   subnets if the host uses them already.
3. `terraform/clusters/lab-a/addons/terraform.tfvars`: the range of MetalLB, next to `mgmt-1`'s in
   the same external prefix.
4. `terraform/clusters/lab-a/platform/terraform.tfvars`: the sizes of the volumes; the zone and the port, if you want others. No secret goes
   in there: the platform needs `TF_VAR_openbao_unseal_key` in the environment and nothing else ([The secrets](#the-secrets)).
5. Names, if you want others. A cluster's name is its directory, `name` in all
   `terraform.tfvars` and `CLUSTER` in the `Makefile`. Names and networks are fixed once a cluster lives.

Another cluster is another directory next to `lab-a`, another network in `k8s_lab_cluster_networks`,
room for its disks in the node pool ([Disks](#disks)), and `make cluster addons CLUSTER=<name>`.

## A repository of its own

Copy the directory, then change where k8s-lab comes from: a comment at each place shows the line.

| File | From | To |
|---|---|---|
| `Makefile` | `K8S_LAB_VERSION :=` | `K8S_LAB_VERSION := v3.3.0`: `make deps` clones the release into `vendor/k8s-lab` |
| `ansible/ansible.cfg` | `roles_path = ../../../ansible/roles` | `roles_path = ../vendor/k8s-lab/ansible/roles` |
| `terraform/clusters/lab-a/*/main.tf`, four `source` | `../../../../../../terraform/modules/…` | `git::https://github.com/kogeler/k8s-lab.git//terraform/modules/…?ref=v3.3.0` |

Copy k8s-lab's `.tool-paths.example` here as `.tool-paths` and put in the paths of this machine. Then `make deps check`. The release is the same in all of them; a new one is a change of
all of them, and `.tool-versions`, `ansible/collections/requirements.yml` and the pins at the end of
`group_vars/all.yml` follow that release. Decide where the state lives (the comment on `backend` in
each root): it is a file next to the root now, and Git ignores it.
