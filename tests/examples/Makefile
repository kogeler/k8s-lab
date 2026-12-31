# examples/<EXAMPLE> on the local test host, through the example's own Makefile. Not a test and
# not in CI: it shows that the example deploys as it is. The harness gives it only what a real host
# has of its own: a VM, LXD, the bridge, the volume group and Ceph's volumes (prepare.yml, from the example's own
# variables), and the VM's address (<example>-host.yml).
#   make up EXAMPLE=example-a      the test host, then deps, host, cluster, addons of the example
#   make verify                    the platform of example-a: what is open, closed, stored, scraped; one Pod at a time taken away
#   make watch SECONDS=600         which of its services answers each second, while something else goes on
#   make down EXAMPLE=example-a    what `up` deployed; the test host stays (`make vm-destroy` at the root)

SHELL := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c

HERE    := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
ROOT    := $(abspath $(HERE)/../..)
EXAMPLE ?= example-a
SECONDS ?= 60
export EXAMPLE
DIR     := $(ROOT)/examples/$(EXAMPLE)
HOST    := $(HERE)/$(EXAMPLE)-host.yml
RUN     := $(MAKE) -C $(DIR) ANSIBLE_ARGS="-e @$(HOST) -e harness_repo_root=$(ROOT)" TF_ARGS="-auto-approve -input=false"

# The test host: the nodes' limits add up to 56 GiB, of which they take some 40. Four disks as on the server the example describes: each has a quarter of the
# RAID 10 of the node pool (400 GiB, two copies) and a volume for Ceph (100, example-a-host.yml).
export K8SLAB_MEM_MB     ?= 61440
export K8SLAB_VCPUS      ?= 24
export K8SLAB_LXD_POOL_DISKS ?= 4
export K8SLAB_LXD_POOL_GB ?= 310

# What the owner of a real host keeps in a secret manager. Not a secret here: a test cluster's state.
export TF_VAR_state_passphrase ?= k8s-lab-tests-not-a-secret
# Another one each time. Only the first ever reaches OpenBao: a cluster keeps the key it has, and is not asked whether it is this one.
export TF_VAR_openbao_unseal_key ?= $(shell openssl rand -base64 32)
export OPENBAO_CHECK_KEY := no

.PHONY: up verify watch down
up:
	$(MAKE) -C $(ROOT)/tests/vagrant/debian13 up
	$(MAKE) -C $(DIR) deps check
	cd $(DIR)/ansible && ansible-playbook $(HERE)/prepare.yml -e @$(HOST) -e harness_repo_root=$(ROOT)
	$(RUN) all

verify:
	python3 -B $(HERE)/verify.py check
	python3 -B $(HERE)/verify.py failures

watch:
	python3 -B $(HERE)/verify.py watch $(SECONDS)

down:
	$(RUN) destroy CLUSTER=lab-a CONFIRM=$$(sed -n 's/^k8s_lab_project_name: "\(.*\)"/\1/p' $(DIR)/ansible/inventory/group_vars/all.yml)
