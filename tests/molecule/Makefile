# Molecule scenarios: `make <scenario>-<action>`, e.g. `substrate-test`,
# `day2-converge`. Each target is a plain `molecule <action> -s
# <scenario>` run from tests/, which is all a scenario needs once the test
# host is up (`make vm-up` at the repository root).
#
#   VARS=alt-vars.yml   apply tests/playbooks/alt-vars.yml on top of the
#                       reference values (every playbook of the scenario)
#   TERRAFORM=tofu      OpenTofu for the workload clusters, their state encrypted

SHELL := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c

HERE      := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
TESTS_DIR := $(abspath $(HERE)/..)
REPO_ROOT := $(abspath $(TESTS_DIR)/..)
.DEFAULT_GOAL := help
include $(REPO_ROOT)/tools.mk
# Molecule's state per scenario, inside this checkout (Molecule's default is
# keyed on the directory name `tests` and shared with any project that has one).
STATE_DIR := $(REPO_ROOT)/.cache/molecule
VARS      :=
TERRAFORM := terraform

include $(TESTS_DIR)/fixtures/terraform/tofu.mk

SCENARIOS := substrate substrate-prepared pool bootstrap management workload-lxc workload-vm routing isolation day2 storage ceph ceph-disk upgrade upgrade-ceph repair reboot gha
ACTIONS   := prepare converge idempotence verify test destroy
# A GitHub Actions runner is slower than the VM.
EXTRA_VARS := $(if $(filter true,$(GITHUB_ACTIONS)),-e @$(HERE)/gha/runner.yml) $(if $(VARS),-e @$(TESTS_DIR)/playbooks/$(VARS))
EXTRA     := $(if $(strip $(EXTRA_VARS)),-- $(EXTRA_VARS))
# The test host's kernel is named at the start and with every failure: its version is not pinned.
SAY_KERNEL = K8SLAB_KERNEL_RELEASE="$$(ssh -F $(REPO_ROOT)/tests/vagrant/debian13/.vagrant/ssh-config host uname -r 2>/dev/null)" \
  ANSIBLE_CALLBACK_PLUGINS=$(HERE)/shared/callbacks ANSIBLE_CALLBACKS_ENABLED=ansible.posix.profile_tasks,test_kernel

# A target is <scenario>-<action>; scenario names contain dashes, actions do not.
action    = $(lastword $(subst -, ,$1))
scenario  = $(1:%-$(call action,$1)=%)

TARGETS := $(foreach s,$(SCENARIOS),$(addprefix $(s)-,$(ACTIONS)))
.PHONY: help reset $(TARGETS)

help:
	@echo "make <scenario>-<action> [VARS=alt-vars.yml] [TERRAFORM=tofu]"
	@echo "  scenarios: $(SCENARIOS)"
	@echo "  actions:   $(ACTIONS)"
	@echo "make reset   forget the Molecule state of this checkout's scenarios"

# The gha scenario changes the machine it runs on (Docker, swap, iptables,
# disks): only inside a GitHub Actions job. Its playbook asserts the same.
# A full `test` starts a new record of the first converge (the verify of
# `management` compares the second run with it).
$(TARGETS):
	@if [ "$(call scenario,$@)" = gha ] && [ "$${GITHUB_ACTIONS:-}" != "true" ]; then \
		echo "ERROR: the gha scenario runs only in GitHub Actions; use the other scenarios on the local VM." >&2; \
		exit 1; \
	fi
	$(if $(filter test,$(call action,$@)),rm -f $(REPO_ROOT)/.artifacts/first-run.json)
	cd $(TESTS_DIR) && $(SAY_KERNEL) MOLECULE_EPHEMERAL_DIRECTORY=$(STATE_DIR)/$(call scenario,$@) \
		$(MOLECULE) $(call action,$@) -s $(call scenario,$@) $(EXTRA)

reset:
	rm -rf $(STATE_DIR)
