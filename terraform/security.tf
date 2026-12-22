# ---------------------------------------------------------------------------
# Roles
# ---------------------------------------------------------------------------
resource "opensearch_role" "logs_reader" {
  role_name           = "logs_reader"
  description         = "Read-only access to app-logs-* (LDAP group os-readers)"
  cluster_permissions = ["cluster_composite_ops_ro"]

  index_permissions {
    index_patterns  = ["app-logs-*"]
    allowed_actions = ["read", "indices:admin/mappings/get", "indices:admin/resolve/index"]
  }

  tenant_permissions {
    tenant_patterns = ["global_tenant"]
    allowed_actions = ["kibana_all_read"]
  }
}

resource "opensearch_role" "logs_writer" {
  role_name           = "logs_writer"
  description         = "Write access to app-logs-* (service account app-writer)"
  cluster_permissions = ["cluster_composite_ops", "cluster_monitor"]

  index_permissions {
    index_patterns  = ["app-logs-*"]
    allowed_actions = ["crud", "create_index"]
  }
}

# ---------------------------------------------------------------------------
# Internal user (service account), password stored in Vault
# ---------------------------------------------------------------------------
resource "opensearch_user" "app_writer" {
  username    = data.vault_kv_secret_v2.app_writer.data["username"]
  password    = data.vault_kv_secret_v2.app_writer.data["password"]
  description = "Application log shipper (managed by Terraform)"
}

# ---------------------------------------------------------------------------
# Role mappings ("role bindings"): LDAP groups arrive as backend roles (group cn)
# NOTE: all_access and kibana_user exist by default; Terraform takes them over.
# ---------------------------------------------------------------------------
resource "opensearch_roles_mapping" "all_access" {
  role_name     = "all_access"
  description   = "Cluster admins: internal admin + LDAP group os-admins"
  backend_roles = ["admin", "os-admins"]
}

resource "opensearch_roles_mapping" "kibana_user" {
  role_name     = "kibana_user"
  description   = "Dashboards access for LDAP users"
  backend_roles = ["kibanauser", "os-admins", "os-readers"]
}

resource "opensearch_roles_mapping" "logs_reader" {
  role_name     = opensearch_role.logs_reader.role_name
  description   = "LDAP group os-readers -> logs_reader"
  backend_roles = ["os-readers"]
}

resource "opensearch_roles_mapping" "logs_writer" {
  role_name   = opensearch_role.logs_writer.role_name
  description = "app-writer -> logs_writer"
  users       = [opensearch_user.app_writer.username]
}
