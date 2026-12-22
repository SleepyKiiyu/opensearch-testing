terraform {
  required_version = ">= 1.6"
  required_providers {
    opensearch = {
      source  = "opensearch-project/opensearch"
      version = "~> 2.5"
    }
    vault = {
      source  = "hashicorp/vault"
      version = "~> 5.14"
    }
  }
  # Local state (terraform.tfstate) - fine for a lab.
}
