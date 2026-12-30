# State and saved plans are written encrypted, never plain: `enforced`. The passphrase comes from the
# environment, TF_VAR_state_passphrase, and is in no file of this repository in the clear (README.md).
# Without it the state is lost. The names below are part of the state: do not rename them.

variable "state_passphrase" {
  description = "Encrypts the state and saved plans; 16 characters or more."
  type        = string
  sensitive   = true
}

terraform {
  encryption {
    key_provider "pbkdf2" "passphrase" {
      passphrase = var.state_passphrase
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
  }
}
