{{/*
Name of a template object: <cluster>-<kind>-<8 hex of the sha256 of its spec>.
Templates are immutable once a Cluster uses them; a changed spec is a new
object, an unchanged spec keeps its name. Argument: (list $ "<kind>"), where
"capi-cluster-class.spec.<kind>" renders the spec; for a worker group's machine
template (list $ "machine" <group>), named after the group.
*/}}
{{- define "capi-cluster-class.templateName" -}}
{{- $root := index . 0 -}}
{{- $kind := index . 1 -}}
{{- $spec := "" -}}
{{- if eq $kind "machine" -}}
{{- $kind = (index . 2).name -}}
{{- $spec = include "capi-cluster-class.spec.machine" (list $root (index . 2)) -}}
{{- else -}}
{{- $spec = include (printf "capi-cluster-class.spec.%s" $kind) $root -}}
{{- end -}}
{{- printf "%s-%s-%s" $root.Values.cluster.name $kind (sha256sum $spec | trunc 8) -}}
{{- end -}}

{{/* Metadata of every object; `$kind` selects the spec. */}}
{{- define "capi-cluster-class.metadata" -}}
{{- $root := index . 0 -}}
name: {{ include "capi-cluster-class.templateName" . }}
namespace: {{ $root.Release.Namespace }}
labels:
  helm.sh/chart: {{ printf "%s-%s" $root.Chart.Name $root.Chart.Version }}
  app.kubernetes.io/name: {{ $root.Chart.Name }}
  app.kubernetes.io/instance: {{ $root.Release.Name }}
  app.kubernetes.io/managed-by: {{ $root.Release.Service }}
  app.kubernetes.io/part-of: cluster-api
{{- end -}}

{{/*
kubelet flags every node needs, then the extras (argument: list $ and the extras).
Unprivileged containers cannot open /dev/kmsg; KubeletInUserNamespace lets the
kubelet start anyway; a virtual machine needs no such concession. The node addresses come from /etc/sysconfig/kubelet
(capi-cluster-class.nodeCommands).
*/}}
{{- define "capi-cluster-class.kubeletArgs" -}}
{{- if eq (index . 0).Values.nodeType "container" }}
- name: feature-gates
  value: KubeletInUserNamespace=true
{{- end }}
- name: provider-id
  value: "lxc:///{{ "{{" }} v1.local_hostname {{ "}}" }}"
{{- with index . 1 }}
{{ toYaml . }}
{{- end }}
{{- end -}}

{{/*
Files every node needs. eth1 is the external network. systemd-networkd takes
its router advertisements and puts the routes they bring into their own table
(4200: outside Calico's route-table range 1-250 and the kernel's 253-255), so
the main table keeps one default route, via eth0, and knows nothing of the
external network: a new external prefix changes no template. Connections that
arrive on eth1 are marked (bit 0x1000: kube-proxy uses 0x4000 and 0x8000, Calico
0xffff0000, Cilium 0xffff0fff), their replies take the mark, and the mark selects that table: what
arrives on eth1 is answered through eth1, everything else leaves through eth0. A
rule on the source address cannot do this: a reply to a VIP is forwarded Pod
traffic, whose source becomes the VIP only after routing. A socket bound to eth1 uses that table too.

eth1 serves Services only. What arrives there passes when it is ICMPv6, belongs
to a known connection or was translated by a Service (a VIP or a NodePort,
ctstate DNAT); the rest is dropped: the API server, etcd, the kubelet and every
other port of the node answer on eth0 alone. eth1 has no IPv4, so IPv4 that
arrives on it (a neighbour can address the eth0 address there) is dropped.

Pods, Services and nodes have addresses in fc00::/7, which no client on the
external network uses: what arrives on eth1 for such an address (a neighbour can
route it to a node) is dropped before a Service could translate it.

A CNI in place of kube-proxy translates before netfilter sees the packet, so for
such a cluster a traffic-control filter in front of the CNI's program does that
(charts/cni-cilium leaves the first priority to it) and nothing is dropped in
FORWARD; a Service whose backend is the node itself (hostNetwork) is then dropped
on eth1 like any port of the node.

The rules live in this node's own network namespace, in chains of their own
in the mangle tables (the image has ip6tables-nft, no nft), loaded in one
transaction per family before the kubelet starts. The host's firewall never sees them. The
kubelet requires them: a node that cannot load them does not join, and its
journal says why.

systemd-networkd keeps the routes and routing rules other components add (Calico's
routes to the other nodes' Pods): by default it deletes all it was not told about,
whenever it configures the interface again. It cannot keep the IPv4 routes when it
takes eth0's address away for a moment, as a restart in a virtual machine or
`networkctl reconfigure` does: the kernel drops them with the address, and the CNI
sets them again: Calico within 90 seconds, Cilium in one to three minutes, later the
more nodes there are.

A node does not upgrade its own packages, which the image would do every day at a time
of its own: a new systemd restarts systemd-networkd, a new containerd its Pods. New
packages come with new nodes.

Docker Hub limits the pulls of an address, and a Pod can name one image only: containerd
asks two mirrors first and goes on when one refuses, has no such image or is not reached.
They only hand out content (`pull`): what a tag means Docker Hub says, not a cache.

A container shares the host's kernel, whose modules and sysctls role host sets.
A virtual machine has its own: the same modules, rbd for Ceph volumes, and the
same sysctls.
*/}}
{{- define "capi-cluster-class.nodeFiles" -}}
{{- if eq .Values.nodeType "virtual-machine" -}}
- path: /etc/modules-load.d/60-k8s-lab.conf
  owner: root:root
  permissions: "0644"
  content: |
    overlay
    br_netfilter
    nf_conntrack
    nft_compat
    xt_connmark
    xt_mark
    xt_conntrack
    vxlan
    rbd
- path: /etc/sysctl.d/60-k8s-lab.conf
  owner: root:root
  permissions: "0644"
  content: |
    net.ipv4.ip_forward = 1
    net.ipv6.conf.all.forwarding = 1
    net.bridge.bridge-nf-call-iptables = 1
    net.bridge.bridge-nf-call-ip6tables = 1
    fs.inotify.max_user_instances = 1024
    fs.inotify.max_user_watches = 1048576
{{ end -}}
- path: /etc/containerd/certs.d/docker.io/hosts.toml
  owner: root:root
  permissions: "0644"
  content: |
    server = "https://registry-1.docker.io"

    [host."https://mirror.gcr.io"]
      capabilities = ["pull"]
      dial_timeout = "5s"

    # Docker's official images only.
    [host."https://public.ecr.aws/v2/docker"]
      capabilities = ["pull"]
      override_path = true
      dial_timeout = "5s"
- path: /etc/apt/apt.conf.d/99-k8s-lab
  owner: root:root
  permissions: "0644"
  content: |
    APT::Periodic::Enable "0";
- path: /etc/systemd/networkd.conf.d/50-k8s-lab.conf
  owner: root:root
  permissions: "0644"
  content: |
    [Network]
    ManageForeignRoutes=no
    ManageForeignRoutingPolicyRules=no
- path: /etc/systemd/network/30-capi-ext.network
  owner: root:root
  permissions: "0644"
  content: |
    [Match]
    Name=eth1

    # The node boots without its external network.
    [Link]
    RequiredForOnline=no

    [Network]
    DHCP=no
    LinkLocalAddressing=ipv6
    IPv6AcceptRA=yes

    [IPv6AcceptRA]
    RouteTable=4200

    [RoutingPolicyRule]
    Family=ipv6
    FirewallMark=0x1000/0x1000
    Table=4200
    Priority=1000

    # What is sent through eth1 by name: MetalLB's answers to neighbour
    # solicitations go to the asker's external address.
    [RoutingPolicyRule]
    Family=ipv6
    OutgoingInterface=eth1
    Table=4200
    Priority=1001
{{- if not .Values.kubeProxy.enabled }}

    # A CNI in place of kube-proxy answers for Services in eBPF, where no mark is
    # seen: it looks the way of an answer up by its source, a VIP or an address of
    # eth1. What is on its way in has a source like that too, but a destination
    # inside: Pods and nodes are in fc00::/7.
    [RoutingPolicyRule]
    Family=ipv6
    From=2000::/3
    To=fc00::/7
    Table=main
    Priority=1002

    [RoutingPolicyRule]
    Family=ipv6
    From=2000::/3
    Table=4200
    Priority=1003
{{- end }}
- path: /etc/k8s-lab/ext-reply.rules
  owner: root:root
  permissions: "0644"
  content: |
    *mangle
    :K8S-LAB-EXT-REPLY - [0:0]
    {{- if .Values.kubeProxy.enabled }}
    -A K8S-LAB-EXT-REPLY -i eth1 -d fc00::/7 -j DROP
    {{- end }}
    -A K8S-LAB-EXT-REPLY -i eth1 -j CONNMARK --set-xmark 0x1000/0x1000
    -A K8S-LAB-EXT-REPLY ! -i eth1 -m connmark --mark 0x1000/0x1000 -j MARK --set-xmark 0x1000/0x1000
    :K8S-LAB-EXT-REPLY-OUT - [0:0]
    -A K8S-LAB-EXT-REPLY-OUT -m connmark --mark 0x1000/0x1000 -j MARK --set-xmark 0x1000/0x1000
    :K8S-LAB-EXT-GUARD - [0:0]
    -A K8S-LAB-EXT-GUARD ! -i eth1 -j RETURN
    -A K8S-LAB-EXT-GUARD -p ipv6-icmp -j RETURN
    -A K8S-LAB-EXT-GUARD -m conntrack --ctstate ESTABLISHED,RELATED,DNAT -j RETURN
    -A K8S-LAB-EXT-GUARD -j DROP
    -A PREROUTING -j K8S-LAB-EXT-REPLY
    -A OUTPUT -j K8S-LAB-EXT-REPLY-OUT
    -A INPUT -j K8S-LAB-EXT-GUARD
    {{- if .Values.kubeProxy.enabled }}
    -A FORWARD -j K8S-LAB-EXT-GUARD
    {{- end }}
    COMMIT
- path: /etc/k8s-lab/ext-guard-v4.rules
  owner: root:root
  permissions: "0644"
  content: |
    *mangle
    :K8S-LAB-EXT-GUARD - [0:0]
    -A K8S-LAB-EXT-GUARD -i eth1 -j DROP
    -A PREROUTING -j K8S-LAB-EXT-GUARD
    COMMIT
- path: /usr/local/sbin/k8s-lab-ext-reply
  owner: root:root
  permissions: "0755"
  content: |
    #!/bin/sh
    # Loads the eth1 rules (k8s-lab-ext-reply.service); says why it cannot.
    set -u
    if ! command -v ip6tables-nft-restore >/dev/null; then
      echo "k8s-lab: this node image has no ip6tables-nft-restore, which the eth1 rules need" >&2
      exit 1
    fi
    # A container's kernel can take an advertisement in the moment before the
    # profile's accept_ra=0 holds. Its route would put the segment into the main
    # table; the address stays, systemd-networkd renews it.
    ip -6 route show table main dev eth1 proto kernel | while read -r prefix _; do
      case $prefix in
        fe80:*) ;;
        *) ip -6 route del "$prefix" dev eth1 table main proto kernel ;;
      esac
    done
    # A restart must not add the jumps twice; the restore re-creates the chains
    # empty and fills them. On a fresh boot there are none to remove.
    ip6tables-nft -t mangle -D PREROUTING -j K8S-LAB-EXT-REPLY 2>/dev/null
    ip6tables-nft -t mangle -D OUTPUT -j K8S-LAB-EXT-REPLY-OUT 2>/dev/null
    ip6tables-nft -t mangle -D INPUT -j K8S-LAB-EXT-GUARD 2>/dev/null
    ip6tables-nft -t mangle -D FORWARD -j K8S-LAB-EXT-GUARD 2>/dev/null
    iptables-nft -t mangle -D PREROUTING -j K8S-LAB-EXT-GUARD 2>/dev/null
    if ! ip6tables-nft-restore --noflush /etc/k8s-lab/ext-reply.rules \
      || ! iptables-nft-restore --noflush /etc/k8s-lab/ext-guard-v4.rules; then
      echo "k8s-lab: loading the eth1 rules failed; the kernel modules nft_compat, xt_connmark, xt_mark and xt_conntrack must be loaded (on the host, for a container: role host does)" >&2
      exit 1
    fi
    {{- if not .Values.kubeProxy.enabled }}
    for _ in $(seq 60); do
      if [ -e /sys/class/net/eth1 ]; then break; fi
      sleep 1
    done
    tc qdisc add dev eth1 clsact 2>/dev/null
    if ! tc filter replace dev eth1 ingress protocol ipv6 pref 1 handle 1 flower dst_ip fc00::/7 action drop; then
      echo "k8s-lab: the filter in front of the CNI on eth1 failed; it needs eth1 and the kernel modules sch_ingress, cls_flower and act_gact" >&2
      exit 1
    fi
    {{- end }}
- path: /etc/systemd/system/k8s-lab-ext-reply.service
  owner: root:root
  permissions: "0644"
  content: |
    [Unit]
    Description=k8s-lab: Services only on eth1, answered through eth1
    Before=kubelet.service

    [Service]
    Type=oneshot
    RemainAfterExit=yes
    ExecStart=/usr/local/sbin/k8s-lab-ext-reply

    [Install]
    WantedBy=multi-user.target
- path: /etc/systemd/system/kubelet.service.d/20-k8s-lab-ext-reply.conf
  owner: root:root
  permissions: "0644"
  content: |
    [Unit]
    Requires=k8s-lab-ext-reply.service
    After=k8s-lab-ext-reply.service
{{- end -}}

{{/*
What the disks of a virtual machine are on (argument: list $ and the medium of the host
disk, empty without one). QEMU does not say, and Linux then takes a disk for a rotating one.
*/}}
{{- define "capi-cluster-class.diskFiles" -}}
{{- $root := index . 0 -}}
{{- if eq $root.Values.nodeType "virtual-machine" -}}
- path: /etc/udev/rules.d/61-k8s-lab-disks.rules
  owner: root:root
  permissions: "0644"
  content: |
    {{- range $disk, $media := dict "root" $root.Values.rootDiskMedia "ceph" (index . 1) }}
    {{- with $media }}
    ACTION!="remove", SUBSYSTEM=="block", ENV{DEVTYPE}=="disk", ENV{ID_SERIAL}=="*_lxd_{{ $disk }}", ATTR{queue/rotational}="{{ ternary "1" "0" (eq . "hdd") }}"
    {{- end }}
    {{- end }}
{{- end -}}
{{- end -}}

{{/*
Commands every node runs before kubeadm, then the extras (argument: list $ and
the extras): a virtual machine loads its modules and sysctls and learns what its disks are; restart systemd-networkd (it reads networkd.conf only when it starts; the
eth0 lease and the eth1 addresses come back within seconds, and the address
loop below waits for them), load the eth1 rules (the unit also runs at every
boot, before the kubelet), then give the kubelet both global eth0 addresses,
IPv4 first. LXD hands them out at boot, so they are read here; the kubelet unit
of the CAPN image reads KUBELET_EXTRA_ARGS from /etc/sysconfig/kubelet.
*/}}
{{- define "capi-cluster-class.nodeCommands" -}}
{{- if eq (index . 0).Values.nodeType "virtual-machine" }}
- systemctl restart systemd-modules-load && sysctl --system
- udevadm control --reload && udevadm trigger --settle --subsystem-match=block
{{- end }}
- systemctl restart systemd-networkd
- systemctl daemon-reload
- systemctl enable --now k8s-lab-ext-reply.service
- |
  set -eu
  for _ in $(seq 1 120); do
    v4=$(ip -o -4 addr show dev eth0 scope global | awk '{split($4,a,"/"); print a[1]; exit}')
    v6=$(ip -o -6 addr show dev eth0 scope global | awk '$0 !~ /(temporary|deprecated|tentative)/ {split($4,a,"/"); print a[1]; exit}')
    if [ -n "$v4" ] && [ -n "$v6" ]; then break; fi
    sleep 1
  done
  test -n "$v4"
  test -n "$v6"
  mkdir -p /etc/sysconfig
  printf 'KUBELET_EXTRA_ARGS=--node-ip=%s,%s\n' "$v4" "$v6" > /etc/sysconfig/kubelet
{{- with index . 1 }}
{{ toYaml . }}
{{- end }}
{{- end -}}

{{/* The LXD image of a machine class (argument: its image value). */}}
{{- define "capi-cluster-class.image" -}}
name: {{ .ref | quote }}
{{- with .fingerprint }}
fingerprint: {{ . | quote }}
{{- end }}
{{- end -}}

{{/*
Spec of a machine template. Argument: list $ and the machine class: its
`profile`, `flavor`, `diskGiB`, `hostDisk`, `image`, `profilesExtra`,
`devicesExtra`. The capi-* profiles come from the lxd role. The root disk is a
volume of its own in the node pool, of that size; a host disk is a virtual machine's.
/dev/k8s-lab holds the devices the host's owner released (lxd_disk_sources).
io.cache=none: LXD opens a block device that is not from its pools as "unsafe", in the host's
page cache and deaf to the guest's flushes, so a power cut would take what Ceph has confirmed.
*/}}
{{- define "capi-cluster-class.machine" -}}
{{- $root := index . 0 -}}
{{- $m := index . 1 -}}
{{- $vm := eq $root.Values.nodeType "virtual-machine" -}}
{{- $devices := list (printf "root,type=disk,path=/,pool=%s,size=%dGiB" $root.Values.storagePool (int $m.diskGiB)) -}}
{{- if and $m.hostDisk (not $vm) -}}
{{- fail "a host disk needs nodeType virtual-machine" -}}
{{- end -}}
{{- with $m.hostDisk -}}
{{- $devices = append $devices (printf "ceph,type=disk,source=/dev/k8s-lab/%s,io.cache=none" .) -}}
{{- end -}}
{{- $devices = concat $devices ($m.devicesExtra | default list) -}}
template:
  spec:
    instanceType: {{ $root.Values.nodeType }}
    {{- with $m.flavor }}
    flavor: {{ . | quote }}
    {{- end }}
    image:
      {{- include "capi-cluster-class.image" $m.image | nindent 6 }}
    profiles:
      - capi-base
      - {{ printf "capi-%s%s" (ternary "vm-" "" $vm) $m.profile }}
      {{- range $m.profilesExtra }}
      - {{ . | quote }}
      {{- end }}
      {{- /* Last, so that no other profile's eth0 wins. */}}
      - {{ printf "capi-net-%s" $root.Values.network }}
    {{- with $devices }}
    devices:
      {{- range . }}
      - {{ . | quote }}
      {{- end }}
    {{- end }}
{{- end -}}

{{/*
Replace a machine whose node is gone for 15 minutes, but only when it is the
only broken one of its group: after a host reboot, or when the network is down,
all of them are, and none is replaced.
*/}}
{{- define "capi-cluster-class.healthCheck" -}}
healthCheck:
  checks:
    nodeStartupTimeoutSeconds: 1800
    unhealthyNodeConditions:
      - {type: Ready, status: Unknown, timeoutSeconds: 900}
      - {type: Ready, status: "False", timeoutSeconds: 900}
  remediation:
    triggerIf:
      unhealthyLessThanOrEqualTo: 1
{{- end -}}

{{/*
How long Cluster API tries to remove the Node of a deleted machine. Its default
of 10 s is over while the API server that answered it leaves with that machine;
the Node would stay, NotReady for good.
*/}}
{{- define "capi-cluster-class.deletion" -}}
deletion:
  nodeDeletionTimeoutSeconds: 600
{{- end -}}

{{- /* Leader election of the control plane's controllers on slow disks; the defaults are 15, 10 and 2 seconds. */}}
{{- define "capi-cluster-class.patientLeases" -}}
- name: leader-elect-lease-duration
  value: "60s"
- name: leader-elect-renew-deadline
  value: "40s"
- name: leader-elect-retry-period
  value: "5s"
{{- end -}}
