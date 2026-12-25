# The lab on one host: `make deps`, then `make host`, `make cluster`, `make addons`.

SHELL := /bin/bash
.ONESHELL:
.SHELLFLAGS := -eu -o pipefail -c
MAKEFLAGS += --no-print-directory

# Where the roles, charts and modules come from. Empty: the repository this example is in. In a
# repository of its own a release tag, which `make deps` clones into vendor/:
#   K8S_LAB_VERSION := v3.0.0
# with the same tag in the `source` lines of terraform/ and `roles_path` of ansible/ansible.cfg
# set to vendor/ (README.md).
K8S_LAB_VERSION ?=
K8S_LAB_URL     ?= https://github.com/kogeler/k8s-lab.git
K8S_LAB         := $(if $(K8S_LAB_VERSION),$(CURDIR)/vendor/k8s-lab,$(abspath $(CURDIR)/../..))

CLUSTER ?= lab-a
ROOTS   := $(CURDIR)/terraform/clusters/$(CLUSTER)
# More arguments for ansible-playbook, e.g. ANSIBLE_ARGS="--ask-become-pass".
ANSIBLE_ARGS ?=

.DEFAULT_GOAL := help
.PHONY: help deps check host cluster addons all destroy

help:
	@awk 'BEGIN {FS = ":.*##"} /^[a-z]+:.*##/ {printf "  %-9s %s\n", $$1, $$2}' $(MAKEFILE_LIST)

deps: ## k8s-lab (when K8S_LAB_VERSION is set), the Ansible collections, the charts' dependencies
	if [ -n "$(K8S_LAB_VERSION)" ] && [ "$$(cat vendor/version 2>/dev/null)" != "$(K8S_LAB_VERSION)" ]; then
	  rm -rf vendor
	  git -c advice.detachedHead=false clone --quiet --depth 1 --branch $(K8S_LAB_VERSION) $(K8S_LAB_URL) vendor/k8s-lab
	  echo "$(K8S_LAB_VERSION)" > vendor/version
	fi
	ansible-galaxy collection install --no-deps -r ansible/collections/requirements.yml -p ansible/collections
	for c in $(K8S_LAB)/charts/*/; do
	  if grep -q '^dependencies:' $$c/Chart.yaml; then helm dependency update $$c >/dev/null; fi
	done

check: ## Syntax and types, without the host
	cd $(CURDIR)/ansible && ansible-playbook --syntax-check playbooks/management.yml playbooks/destroy.yml
	for r in cluster addons; do
	  terraform -chdir=$(ROOTS)/$$r init -backend=false -input=false >/dev/null
	  terraform -chdir=$(ROOTS)/$$r validate
	done

host: ## The host's LXD objects and mgmt-1: first run, every change, every upgrade
	cd $(CURDIR)/ansible && ansible-playbook playbooks/management.yml $(ANSIBLE_ARGS)

cluster: ## The machines of the workload cluster: first run, every change, every upgrade
	terraform -chdir=$(ROOTS)/cluster init -input=false
	terraform -chdir=$(ROOTS)/cluster apply $(TF_ARGS)

addons: ## Its CNI, MetalLB and Ceph, the checks, credentials/<cluster>.kubeconfig; after every `cluster`
	terraform -chdir=$(ROOTS)/addons init -input=false
	terraform -chdir=$(ROOTS)/addons apply $(TF_ARGS)
	umask 077
	terraform -chdir=$(ROOTS)/addons output -raw kubeconfig > credentials/$(CLUSTER).kubeconfig

all: ## host, cluster, addons
	@for t in host cluster addons; do $(MAKE) $$t; done

destroy: ## Everything of the above, the data on the volumes included; CONFIRM=<k8s_lab_project_name>
	@test -n "$(CONFIRM)" || { echo "ERROR: this removes both clusters and their data: make destroy CONFIRM=<k8s_lab_project_name>" >&2; exit 1; }
	for r in addons cluster; do
	  terraform -chdir=$(ROOTS)/$$r init -input=false >/dev/null
	  if [ -n "$$(terraform -chdir=$(ROOTS)/$$r state list 2>/dev/null)" ]; then terraform -chdir=$(ROOTS)/$$r destroy $(TF_ARGS); fi
	done
	(cd $(CURDIR)/ansible && ansible-playbook playbooks/destroy.yml -e confirm=$(CONFIRM) $(ANSIBLE_ARGS))
	rm -f credentials/$(CLUSTER).kubeconfig credentials/mgmt.kubeconfig credentials/bootstrap.kubeconfig credentials/handoff.json
