# examples/<EXAMPLE> on the local test host, through the example's own Makefile. Not a test and
# not in CI: it shows that the example deploys as it is. The harness gives it only what a real host
# has of its own: a VM, LXD, the bridge, the volume group and Ceph's volumes (prepare.yml, from the example's own
# variables), and the VM's address (<example>-host.yml).
#   make up EXAMPLE=example-a      the test host, then deps, host, cluster, addons of the example
#   make down EXAMPLE=example-a    what `up` deployed; the test host stays (`make vm-destroy` at the root)

SHELL := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c

HERE    := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
ROOT    := $(abspath $(HERE)/../..)
EXAMPLE ?= example-a
DIR     := $(ROOT)/examples/$(EXAMPLE)
HOST    := $(HERE)/$(EXAMPLE)-host.yml
RUN     := $(MAKE) -C $(DIR) ANSIBLE_ARGS="-e @$(HOST) -e harness_repo_root=$(ROOT)" TF_ARGS="-auto-approve -input=false"

# The test host: the nodes' limits add up to 56 GiB.
export K8SLAB_MEM_MB     ?= 77824
export K8SLAB_VCPUS      ?= 24
export K8SLAB_LXD_POOL_GB ?= 440
export K8SLAB_CEPH_DISKS ?= 4

# What the owner of a real host keeps in a secret manager. Not a secret here: a test cluster's state.
export TF_VAR_state_passphrase ?= k8s-lab-tests-not-a-secret

.PHONY: up down
up:
	$(MAKE) -C $(ROOT)/tests/vagrant/debian13 up
	$(MAKE) -C $(DIR) deps check
	cd $(DIR)/ansible && ansible-playbook $(HERE)/prepare.yml -e @$(HOST) -e harness_repo_root=$(ROOT)
	$(RUN) all

down:
	$(RUN) destroy CLUSTER=lab-a CONFIRM=$$(sed -n 's/^k8s_lab_project_name: "\(.*\)"/\1/p' $(DIR)/ansible/inventory/group_vars/all.yml)
