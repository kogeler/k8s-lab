# The lab on one host: `make deps`, then `make host`, `make cluster`, `make addons`, `make platform`.

SHELL := /bin/bash
.ONESHELL:
.SHELLFLAGS := -eu -o pipefail -c
MAKEFLAGS += --no-print-directory

# Where the roles, charts and modules come from. Empty: the repository this example is in. In a
# repository of its own a release tag, which `make deps` clones into vendor/:
#   K8S_LAB_VERSION := v3.3.0
# with the same tag in the `source` lines of terraform/ and `roles_path` of ansible/ansible.cfg
# set to vendor/ (README.md).
K8S_LAB_VERSION :=
K8S_LAB_URL     := https://github.com/kogeler/k8s-lab.git
K8S_LAB         := $(if $(K8S_LAB_VERSION),$(CURDIR)/vendor/k8s-lab,$(abspath $(CURDIR)/../..))

.DEFAULT_GOAL := help

# Which programs run is not up to the shell: k8s-lab's tools.mk takes those of .tool-paths (in a repository of its own this directory's, else
# k8s-lab's), checks their versions before the first target, and makes the Python environment of k8s-lab's uv.lock.
ifneq ($(K8S_LAB_VERSION),)
TOOL_PATHS := $(CURDIR)/.tool-paths
ifneq ($(K8S_LAB_VERSION),$(shell cat vendor/version 2>/dev/null))
# Only `deps` takes another version: the collections and the charts' dependencies belong to it.
$(K8S_LAB)/tools.mk: FORCE
	@[ -n "$(filter deps,$(MAKECMDGOALS))" ] || { echo "ERROR: vendor/ does not have k8s-lab $(K8S_LAB_VERSION): make deps" >&2; exit 1; }
	rm -rf vendor
	git -c advice.detachedHead=false clone --quiet --depth 1 --branch $(K8S_LAB_VERSION) $(K8S_LAB_URL) vendor/k8s-lab
	echo "$(K8S_LAB_VERSION)" > vendor/version
FORCE:
endif
endif
ifneq ($(filter-out help,$(or $(MAKECMDGOALS),help)),)
include $(K8S_LAB)/tools.mk
endif

# The roots of the workload cluster are applied with OpenTofu, which encrypts their state: `cluster`,
# `addons`, `platform` and the destroy targets need TF_VAR_state_passphrase in the environment (README.md, The state);
# `platform` also TF_VAR_openbao_unseal_key (README.md, The secrets).
CLUSTER := lab-a
ROOTS   := $(CURDIR)/terraform/clusters/$(CLUSTER)
# More arguments for ansible-playbook, e.g. ANSIBLE_ARGS="--ask-become-pass", and for `tofu apply` and `tofu destroy`.
ANSIBLE_ARGS :=
TF_ARGS      :=

# The cluster's roots there are: `platform` is optional.
PRESENT = $(notdir $(patsubst %/main.tf,%,$(wildcard $(ROOTS)/*/main.tf)))

.PHONY: help deps check host cluster addons platform all destroy-cluster destroy
.PHONY: secret-show secret-rotate secret-set openbao-snapshot openbao-restore openbao-rewrap

help:
	@awk 'BEGIN {FS = ":.*##"} /^[a-z-]+:.*##/ {printf "  %-16s %s\n", $$1, $$2}' $(MAKEFILE_LIST)

deps: ## k8s-lab (when K8S_LAB_VERSION is set), the Ansible collections, the charts' dependencies
	# There, for ansible.cfg: a collection somewhere else on the runner would count as installed and not be found later.
	(cd ansible && ansible-galaxy collection install --no-deps -r collections/requirements.yml -p collections)
	for c in $(K8S_LAB)/charts/*/; do
	  if grep -q '^dependencies:' $$c/Chart.yaml; then helm dependency update $$c >/dev/null; fi
	done

check: ## Syntax and types, without the host
	cd $(CURDIR)/ansible && ansible-playbook --syntax-check playbooks/management.yml playbooks/destroy.yml
	for r in $(PRESENT); do
	  tofu -chdir=$(ROOTS)/$$r init -backend=false -input=false >/dev/null
	  tofu -chdir=$(ROOTS)/$$r validate
	done

host: ## The host's LXD objects and mgmt-1: first run, every change, every upgrade
	cd $(CURDIR)/ansible && ansible-playbook playbooks/management.yml $(ANSIBLE_ARGS)

cluster: ## The machines of the workload cluster: first run, every change, every upgrade
	tofu -chdir=$(ROOTS)/cluster init -input=false
	tofu -chdir=$(ROOTS)/cluster apply $(TF_ARGS)

addons: ## Its CNI, MetalLB and Ceph, the checks, credentials/<cluster>.kubeconfig; after every `cluster`
	tofu -chdir=$(ROOTS)/addons init -input=false
	tofu -chdir=$(ROOTS)/addons apply $(TF_ARGS)
	umask 077
	tofu -chdir=$(ROOTS)/addons output -raw kubeconfig > credentials/$(CLUSTER).kubeconfig

platform: ## Ingress, certificates, OpenBao with every password, Argo CD, metrics, logs, Grafana; credentials/<cluster>-ca.crt; ends with both pages fetched through the host's port
	[ "$${OPENBAO_CHECK_KEY:-yes}" = no ] || ./openbao.sh $(CLUSTER) check-key
	tofu -chdir=$(ROOTS)/platform init -input=false
	tofu -chdir=$(ROOTS)/platform apply $(TF_ARGS)
	kubectl="kubectl --kubeconfig credentials/$(CLUSTER).kubeconfig"
	$$kubectl -n cert-manager wait certificate/internal-ca --for=condition=Ready --timeout=300s
	$$kubectl -n traefik-internal wait certificate/wildcard --for=condition=Ready --timeout=300s
	# What the operator makes of its objects; Helm waits for none. A rule it does not take stops here.
	$$kubectl -n victoria-metrics wait vmcluster/metrics vmagent/metrics vmalertmanager/metrics vmalert/metrics \
	  --for=jsonpath='{.status.updateStatus}'=operational --timeout=900s
	$$kubectl -n victoria-metrics wait vmrule --all --for=jsonpath='{.status.updateStatus}'=operational --timeout=120s
	$$kubectl -n cert-manager get secret internal-ca -o 'jsonpath={.data.tls\.crt}' | base64 -d > credentials/$(CLUSTER)-ca.crt
	out() { tofu -chdir=$(ROOTS)/platform output -raw $$1; }
	port=$$(out port)
	for host in argocd.$$(out domain) grafana.$$(out domain); do
	  curl -sSL --fail --retry 30 --retry-delay 5 --retry-all-errors --noproxy '*' --cacert credentials/$(CLUSTER)-ca.crt \
	    --resolve "$$host:$$port:$$(out host_address)" -o /dev/null "https://$$host:$$port/"
	  echo "== https://$$host:$$port answers on $$(out host_address)"
	done
	echo "== the CA to import is credentials/$(CLUSTER)-ca.crt"
	./openbao.sh $(CLUSTER) snapshot

secret-show: ## Print a secret of the platform; APP=argocd NAME=admin-password
	@./openbao.sh $(CLUSTER) show "$(APP)" "$(NAME)"

secret-rotate: ## Another value for a generated secret; APP=<namespace> NAME=<name>
	@./openbao.sh $(CLUSTER) rotate "$(APP)" "$(NAME)"

secret-set: ## A value of your own from the standard input; APP=<namespace> NAME=<name>
	@./openbao.sh $(CLUSTER) set "$(APP)" "$(NAME)"

openbao-snapshot: ## All of OpenBao into credentials/backup/<cluster>/, encrypted under the unseal key
	@./openbao.sh $(CLUSTER) snapshot

openbao-restore: ## Put a snapshot in place of what OpenBao holds; FILE=credentials/backup/<cluster>/openbao-….snap
	@./openbao.sh $(CLUSTER) restore "$(FILE)"

openbao-rewrap: ## While the unseal key is changed: put what OpenBao holds under the new one
	@./openbao.sh $(CLUSTER) rewrap

all: ## host, cluster, addons and, where there is one, platform
	@for t in host cluster addons $(filter platform,$(PRESENT)); do $(MAKE) $$t; done

# What is destroyed is named on the command line: no default, nothing from the environment.
destroy-cluster: ## One workload cluster and its data, nothing else; CLUSTER=<name> CONFIRM=<name>
	@if [ "$(origin CLUSTER)" != "command line" ] || [ ! -d "$(ROOTS)" ]; then
	  echo "ERROR: name the cluster: make destroy-cluster CLUSTER=<one of: $$(ls terraform/clusters | xargs)> CONFIRM=<the same>" >&2; exit 1
	fi
	if [ "$(CONFIRM)" != "$(CLUSTER)" ]; then
	  echo "ERROR: this removes $(CLUSTER) and its data: make destroy-cluster CLUSTER=$(CLUSTER) CONFIRM=$(CLUSTER)" >&2; exit 1
	fi
	# The input has to be there, and nothing reads it.
	export TF_VAR_openbao_unseal_key="$${TF_VAR_openbao_unseal_key:-$$(openssl rand -base64 32)}"
	for r in $(filter platform,$(PRESENT)) addons cluster; do
	  tofu -chdir=$(ROOTS)/$$r init -input=false >/dev/null
	  if [ -n "$$(tofu -chdir=$(ROOTS)/$$r state list 2>/dev/null)" ]; then tofu -chdir=$(ROOTS)/$$r destroy $(TF_ARGS); fi
	done
	rm -f credentials/$(CLUSTER).kubeconfig credentials/$(CLUSTER)-ca.crt

destroy: ## The last workload cluster, mgmt-1 and all else of the above; CLUSTER=<name> CONFIRM=<k8s_lab_project_name>
	@if [ "$(origin CLUSTER)" != "command line" ] || [ ! -d "$(ROOTS)" ]; then
	  echo "ERROR: name the workload cluster that goes with mgmt-1: make destroy CLUSTER=<one of: $$(ls terraform/clusters | xargs)> CONFIRM=<k8s_lab_project_name>" >&2; exit 1
	fi
	# Asked before anything is deleted: the confirmation, and that no other workload cluster is left.
	(cd $(CURDIR)/ansible && ansible-playbook playbooks/destroy.yml --tags before -e "confirm=$(CONFIRM)" -e going=$(CLUSTER) $(ANSIBLE_ARGS))
	$(MAKE) destroy-cluster CLUSTER=$(CLUSTER) CONFIRM=$(CLUSTER)
	(cd $(CURDIR)/ansible && ansible-playbook playbooks/destroy.yml -e "confirm=$(CONFIRM)" $(ANSIBLE_ARGS))
	rm -f credentials/mgmt.kubeconfig credentials/bootstrap.kubeconfig credentials/handoff.json
