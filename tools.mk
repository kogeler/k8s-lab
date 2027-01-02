# The programs of the harness: which one runs is not up to the shell `make` is called from. Every Makefile of this repository includes this file, and
# an example the one of the k8s-lab it takes its roles from.
#
# .tool-paths, not in Git, has the full paths of the installed programs of .tool-versions and of a Python (.tool-paths.example). Before the first
# target scripts/tools.sh compares their versions and stops when one does not fit. Nothing is installed but .venv, from uv.lock.

K8S_LAB_ROOT := $(patsubst %/,%,$(dir $(abspath $(lastword $(MAKEFILE_LIST)))))
ifneq ($(origin TOOL_PATHS),file)
TOOL_PATHS := $(K8S_LAB_ROOT)/.tool-paths
endif

ANSIBLE_PLAY   := $(K8S_LAB_ROOT)/.venv/bin/ansible-playbook
ANSIBLE_GALAXY := $(K8S_LAB_ROOT)/.venv/bin/ansible-galaxy
ANSIBLE_LINT   := $(K8S_LAB_ROOT)/.venv/bin/ansible-lint
YAMLLINT       := $(K8S_LAB_ROOT)/.venv/bin/yamllint
MOLECULE       := $(K8S_LAB_ROOT)/.venv/bin/molecule
MKDOCS         := $(K8S_LAB_ROOT)/.venv/bin/mkdocs
PYTHON         := $(K8S_LAB_ROOT)/.venv/bin/python3
UV             := $(K8S_LAB_ROOT)/.cache/bin/uv
HELM           := $(K8S_LAB_ROOT)/.cache/bin/helm
KUBECTL        := $(K8S_LAB_ROOT)/.cache/bin/kubectl
TOFU           := $(K8S_LAB_ROOT)/.cache/bin/tofu
TFLINT         := $(K8S_LAB_ROOT)/.cache/bin/tflint
TERRAFORM_DOCS := $(K8S_LAB_ROOT)/.cache/bin/terraform-docs
KUBECONFORM    := $(K8S_LAB_ROOT)/.cache/bin/kubeconform
SHELLCHECK     := $(K8S_LAB_ROOT)/.cache/bin/shellcheck
ACTIONLINT     := $(K8S_LAB_ROOT)/.cache/bin/actionlint

# The roles, the Terraform modules and Ansible's Helm modules look for `helm`, `kubectl` and `python3` by name: they find the same ones. The caller's
# PATH is not used; the rest (git, ssh, jq, vagrant, virsh) is the system's.
export PATH := $(K8S_LAB_ROOT)/.cache/bin:$(K8S_LAB_ROOT)/.venv/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/snap/bin
# With these from the caller's shell the same program would do something else.
unexport VIRTUAL_ENV PYTHONPATH PYTHONHOME PYTHONSTARTUP KUBECONFIG HELM_NAMESPACE HELM_KUBECONTEXT HELM_KUBEAPISERVER HELM_KUBETOKEN
unexport ANSIBLE_CONFIG ANSIBLE_ROLES_PATH ANSIBLE_INVENTORY ANSIBLE_LIBRARY ANSIBLE_TAGS ANSIBLE_SKIP_TAGS ANSIBLE_LIMIT
unexport TF_CLI_CONFIG_FILE TF_CLI_ARGS TF_CLI_ARGS_init TF_CLI_ARGS_plan TF_CLI_ARGS_apply TF_CLI_ARGS_destroy TF_DATA_DIR TF_WORKSPACE

# Once per run: a make that this one calls finds it done. `help` needs no program.
ifneq ($(or $(MAKECMDGOALS),$(.DEFAULT_GOAL)),help)
ifneq ($(if $(filter-out 0,$(MAKELEVEL)),$(K8S_LAB_TOOLS_READY)),$(K8S_LAB_ROOT))
$(shell /bin/bash $(K8S_LAB_ROOT)/scripts/tools.sh $(K8S_LAB_ROOT) $(TOOL_PATHS) >&2)
ifneq ($(.SHELLSTATUS),0)
$(error the programs of the harness are not as they have to be, see above)
endif
export K8S_LAB_TOOLS_READY := $(K8S_LAB_ROOT)
endif
endif
