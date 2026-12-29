# TERRAFORM=tofu: OpenTofu instead of Terraform on the roots of the test clusters, with their state
# and plans encrypted. The passphrase protects nothing: the state is of a test cluster.

ifeq ($(notdir $(TERRAFORM)),tofu)
define TF_ENCRYPTION
key_provider "pbkdf2" "passphrase" {
  passphrase = "k8s-lab-tests-not-a-secret"
}
method "aes_gcm" "state" {
  keys = key_provider.pbkdf2.passphrase
}
state {
  method   = method.aes_gcm.state
  enforced = true
}
plan {
  method   = method.aes_gcm.state
  enforced = true
}
endef
export TF_ENCRYPTION
endif
export TERRAFORM
