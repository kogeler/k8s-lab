#!/usr/bin/env bash
# Render check of charts/capi-cluster-class object names (part of `make check`):
# the same values give the same names; a changed template value renames exactly
# that template; the ClusterClass keeps the cluster's name; reserved kubelet
# arguments are refused.
# Usage: tests/charts/class-names.sh [helm]
set -euo pipefail
helm=${1:-helm}
chart=$(cd "$(dirname "$0")/../../charts/capi-cluster-class" && pwd)
base=(-f "$chart/ci/default-values.yaml")

names() {
  "$helm" template k8s-lab-ci-class "$chart" "${base[@]}" "$@" \
    | awk '/^kind:/ {kind = $2} /^  name:/ {print kind, $2}' | sort
}

# Prints the objects (name without its hash) whose names differ between two renders.
changed() {
  { diff <(echo "$1") <(echo "$2") || true; } \
    | awk '/^[<>]/ {sub(/-[0-9a-f]+$/, "", $3); print $3}' | sort -u | tr '\n' ' '
}

expect() {
  local what=$1 want=$2 got
  got=$(changed "$reference" "$3")
  if [ "$got" != "$want" ]; then
    echo "class-names: $what: renamed '$got', expected '$want'" >&2
    exit 1
  fi
}

reference=$(names)
echo "$reference"
grep -qx 'ClusterClass k8s-lab-ci' <<<"$reference" || { echo "class-names: ClusterClass is not named after the cluster" >&2; exit 1; }

expect "same values" "" "$(names)"
expect "a control-plane kubelet argument" "k8s-lab-ci-kcp " \
  "$(names --set-json 'controlPlane.kubeletExtraArgs=[{"name":"max-pods","value":"120"}]')"
expect "the control-plane flavor" "k8s-lab-ci-cp " "$(names --set controlPlane.flavor=c4-m8)"
expect "a worker group's flavor" "k8s-lab-ci-default " \
  "$(names --set-json 'workerGroups=[{"name":"default","flavor":"c4-m8","diskGiB":20}]')"
expect "a worker command" "k8s-lab-ci-worker-boot " "$(names --set-json 'worker.preKubeadmCommands=["true"]')"
expect "the load-balancer flavor" "k8s-lab-ci-infra " "$(names --set loadBalancer.flavor=c1-m1)"

expect "the network" "k8s-lab-ci-cp k8s-lab-ci-default k8s-lab-ci-infra " "$(names --set network=capi-two)"

groups='workerGroups=[{"name":"default","flavor":"c2-m4","diskGiB":20},{"name":"big","flavor":"FLAVOR","diskGiB":20}]'
reference=$(names --set-json "${groups/FLAVOR/c4-m8}")
expect "one of two groups" "k8s-lab-ci-big " "$(names --set-json "${groups/FLAVOR/c4-m16}")"

expect "one group's disk" "k8s-lab-ci-big " "$(names --set-json "$(sed 's/20}]$/40}]/;s/FLAVOR/c4-m8/' <<<"$groups")")"

# A storage node deletes unused images early; the other workers keep kubelet's default.
storage='workerGroups=[{"name":"default","flavor":"c2-m4","diskGiB":20},{"name":"store","flavor":"c2-m4","diskGiB":20,"hostDisk":"ceph-a"}]'
rendered=$("$helm" template k8s-lab-ci-class "$chart" "${base[@]}" --set nodeType=virtual-machine --set-json "$storage")
if [ "$(grep -c 'name: image-gc-high-threshold' <<<"$rendered")" != 1 ] || [ "$(grep -cE '^  name: k8s-lab-ci-(worker|storage)-boot-' <<<"$rendered")" != 2 ]; then
  echo "class-names: a storage group does not have a bootstrap configuration of its own with the image limits" >&2
  exit 1
fi

if names --set-json 'worker.kubeletExtraArgs=[{"name":"node-ip","value":"10.0.0.1"}]' >/dev/null 2>&1; then
  echo "class-names: a reserved kubelet argument was accepted" >&2
  exit 1
fi
if names --set-json 'worker.devicesExtra=["eth0,type=nic,nictype=bridged,parent=other"]' >/dev/null 2>&1; then
  echo "class-names: a device on another network was accepted" >&2
  exit 1
fi
echo "class-names: ok"
