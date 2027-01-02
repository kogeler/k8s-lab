# examples/<EXAMPLE> on the local test host, through the example's own Makefile. Not in CI: no runner has
# room for it. The harness gives it only what a real host
# has of its own: a VM, LXD, the bridge, the volume group and Ceph's volumes (prepare.yml, from the example's own
# variables), and the VM's address (<example>-host.yml).
#   make up EXAMPLE=example-a      the test host, then deps, host, cluster, addons of the example
#   make platform                  the platform of the example once more, after a change of it
#   make verify                    the platform of example-a: what is open, closed, stored, scraped; one Pod at a time taken away
#   make again                     all of the example once more: nothing may change
#   make test                      up, verify, again; on a new VM: `make test-suite SUITE=example-a` at the root
#   make watch SECONDS=600         which of its services answers each second, while something else goes on
#   make down EXAMPLE=example-a    destroys what `up` deployed; no other target does. The test host stays (`make vm-destroy` at the root)

SHELL := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c

HERE    := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
ROOT    := $(abspath $(HERE)/../..)
include $(ROOT)/tools.mk
EXAMPLE := example-a
SECONDS := 60
export EXAMPLE
DIR     := $(ROOT)/examples/$(EXAMPLE)
HOST    := $(HERE)/$(EXAMPLE)-host.yml
RUN     := $(MAKE) -C $(DIR) ANSIBLE_ARGS="-e @$(HOST) -e harness_repo_root=$(ROOT)" TF_ARGS="-auto-approve -input=false"

# The test host, when it is created from here: size `example` of tests/suites.yml.
size = $(shell sed -n 's/^  example: .*$1: *\([0-9]*\).*/\1/p' $(ROOT)/tests/suites.yml)
export K8SLAB_MEM_MB         ?= $(call size,K8SLAB_MEM_MB)
export K8SLAB_VCPUS          ?= $(call size,K8SLAB_VCPUS)
export K8SLAB_LXD_POOL_DISKS ?= $(call size,K8SLAB_LXD_POOL_DISKS)
export K8SLAB_LXD_POOL_GB    ?= $(call size,K8SLAB_LXD_POOL_GB)

# What the owner of a real host keeps in a secret manager. Not a secret here: a test cluster's state.
export TF_VAR_state_passphrase := k8s-lab-tests-not-a-secret
# Another one each time. Only the first ever reaches OpenBao: a cluster keeps the key it has, and is not asked whether it is this one.
export TF_VAR_openbao_unseal_key := $(shell openssl rand -base64 32)
export OPENBAO_CHECK_KEY := no

.PHONY: up platform verify again test watch down
up:
	$(MAKE) -C $(ROOT)/tests/vagrant/debian13 up
	$(MAKE) -C $(DIR) deps check
	cd $(DIR)/ansible && $(ANSIBLE_PLAY) $(HERE)/prepare.yml -e @$(HOST) -e harness_repo_root=$(ROOT)
	$(RUN) all

platform:
	$(RUN) platform

verify:
	$(PYTHON) -B $(HERE)/verify.py check
	$(PYTHON) -B $(HERE)/verify.py failures

# The playbook ends with a line for the host, `tofu apply` with one for each root.
AGAIN := $(ROOT)/.cache/example-again.log
again:
	$(RUN) all 2>&1 | tee $(AGAIN)
	@! grep -E 'Resources: [0-9]+ added| ok=[0-9]+ +changed=' $(AGAIN) \
	  | grep -vE 'Resources: 0 added, 0 changed, 0 destroyed| changed=0 +unreachable=0 +failed=0 ' \
	  || { echo "ERROR: the second run changed what the lines above say" >&2; exit 1; }
	@[ "$$(grep -c 'Resources: 0 added' $(AGAIN))" = $(words $(wildcard $(DIR)/terraform/clusters/lab-a/*/main.tf)) ] && grep -q ' changed=0 ' $(AGAIN) \
	  || { echo "ERROR: the second run has not the playbook and every root in it: $(AGAIN)" >&2; exit 1; }
	@echo "== once more: nothing changed"

test:
	$(MAKE) up
	$(MAKE) verify
	$(MAKE) again

watch:
	$(PYTHON) -B $(HERE)/verify.py watch $(SECONDS)

down:
	$(RUN) destroy CLUSTER=lab-a CONFIRM=$$(sed -n 's/^k8s_lab_project_name: "\(.*\)"/\1/p' $(DIR)/ansible/inventory/group_vars/all.yml)
