# OpenSearch configuration as code - runs INSIDE the cluster as an Argo CD PostSync Job
# (charts/product/opensearch-cluster/templates/terraform.yaml): no REST API ingress needed.
terraform {
  required_version = ">= 1.11"
  required_providers {
    opensearch = {
      source  = "opensearch-project/opensearch"
      version = "2.6.0"
    }
  }
  # State in a Kubernetes Secret (tfstate-default-opensearch-config) of the environment's
  # namespace, locked with a Lease. Namespace given at init: -backend-config=namespace=<ns>
  backend "kubernetes" {
    secret_suffix     = "opensearch-config"
    in_cluster_config = true
  }
}

provider "opensearch" {
  url                = var.opensearch_url
  username           = var.admin_username
  password           = var.admin_password
  cacert_file        = var.ca_file # verify the cluster certificate with the lab CA
  sniff              = false
  healthcheck        = false
  opensearch_version = var.opensearch_version
}
