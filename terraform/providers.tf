# The Terraform workspace IS the environment (scripts/tf.sh selects it):
# workspace "main" -> Vault secret/main/opensearch/*, cluster main-opensearch.
locals {
  environment = terraform.workspace
  vault_path  = "${local.environment}/opensearch"
}

provider "vault" {
  address = var.vault_addr
  # token: VAULT_TOKEN env var (dev root token "root")
}

# Admin credentials for the provider: ephemeral -> read from Vault at every run,
# never persisted in the Terraform state.
ephemeral "vault_kv_secret_v2" "admin" {
  mount = "secret"
  name  = "${local.vault_path}/admin"
}

# app-writer password: opensearch_user stores the password in state anyway,
# so a regular data source is used here.
data "vault_kv_secret_v2" "app_writer" {
  mount = "secret"
  name  = "${local.vault_path}/app-writer"
}

provider "opensearch" {
  url                = var.opensearch_url
  username           = ephemeral.vault_kv_secret_v2.admin.data["username"]
  password           = ephemeral.vault_kv_secret_v2.admin.data["password"]
  cacert_file        = var.ca_file
  sniff              = false
  healthcheck        = false
  opensearch_version = "3.10.0"
}
