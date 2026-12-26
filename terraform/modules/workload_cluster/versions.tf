terraform {
  required_version = ">= 1.9"

  required_providers {
    external = {
      source  = "hashicorp/external"
      version = ">= 2.3"
    }
    helm = {
      source  = "hashicorp/helm"
      version = ">= 3.3"
    }
  }
}
