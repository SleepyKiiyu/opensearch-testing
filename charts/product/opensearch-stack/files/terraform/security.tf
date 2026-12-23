# =============================================================================================
# Roles, role mappings ("role bindings") and service users.
# LDAP group cn values arrive as BACKEND ROLES; mappings turn them into OpenSearch roles.
#   opensearch-admins   -> all_access (+ kibana_user)                       = full admin
#   opensearch-readonly -> readonly_all + kibana_user + dashboards_read_only = read EVERY index, UI read-only
# =============================================================================================

# --- Read-only on every index ---------------------------------------------------------------
resource "opensearch_role" "readonly_all" {
  role_name           = "readonly_all"
  description         = "Read every index (incl. data streams), no write, no admin (LDAP opensearch-readonly)"
  cluster_permissions = ["cluster_composite_ops_ro", "cluster_monitor"]

  index_permissions {
    index_patterns  = ["*"]
    allowed_actions = ["read", "indices_monitor", "indices:admin/get", "indices:admin/mappings/get", "indices:admin/resolve/index"]
  }

  tenant_permissions {
    tenant_patterns = ["global_tenant"]
    allowed_actions = ["kibana_all_read"]
  }
}

# Marker role: Dashboards puts users having it in read-only mode
# (opensearch_dashboards.yml: opensearch_security.readonly_mode.roles)
resource "opensearch_role" "dashboards_read_only" {
  role_name           = "dashboards_read_only"
  description         = "Marker role: OpenSearch Dashboards read-only mode"
  cluster_permissions = ["cluster_composite_ops_ro"]
}

# --- Service accounts -----------------------------------------------------------------------
resource "opensearch_role" "logs_writer" {
  role_name           = "logs_writer"
  description         = "Write to the app-logs data stream only (log-producer)"
  cluster_permissions = ["cluster_composite_ops", "cluster_monitor"]

  index_permissions {
    index_patterns  = ["app-logs*", ".ds-app-logs*"]
    allowed_actions = ["crud", "create_index", "indices:admin/mapping/put"]
  }
}

resource "opensearch_role" "prometheus_exporter" {
  role_name           = "prometheus_exporter"
  description         = "Read cluster/node metrics for the Prometheus exporter plugin"
  cluster_permissions = ["cluster_monitor"]

  index_permissions {
    index_patterns  = ["*"]
    allowed_actions = ["indices_monitor"]
  }
}

resource "opensearch_user" "app_writer" {
  username    = "app-writer"
  password    = var.app_writer_password
  description = "log-producer service account (password: Vault secret/${var.environment}/opensearch/app-writer)"
}

resource "opensearch_user" "monitoring" {
  username    = "monitoring"
  password    = var.monitoring_password
  description = "Prometheus scrape account (password: Vault secret/${var.environment}/opensearch/monitoring)"
}

# --- Role mappings --------------------------------------------------------------------------
# all_access / kibana_user exist by default: Terraform takes them over (create = overwrite).
resource "opensearch_roles_mapping" "all_access" {
  role_name     = "all_access"
  description   = "Internal admin + LDAP group opensearch-admins"
  backend_roles = ["admin", "opensearch-admins"]
}

resource "opensearch_roles_mapping" "kibana_user" {
  role_name     = "kibana_user"
  description   = "Dashboards access for every LDAP OpenSearch group"
  backend_roles = ["opensearch-admins", "opensearch-readonly"]
}

resource "opensearch_roles_mapping" "readonly_all" {
  role_name     = opensearch_role.readonly_all.role_name
  backend_roles = ["opensearch-readonly"]
}

resource "opensearch_roles_mapping" "dashboards_read_only" {
  role_name     = opensearch_role.dashboards_read_only.role_name
  backend_roles = ["opensearch-readonly"]
}

resource "opensearch_roles_mapping" "logs_writer" {
  role_name = opensearch_role.logs_writer.role_name
  users     = [opensearch_user.app_writer.username]
}

resource "opensearch_roles_mapping" "prometheus_exporter" {
  role_name = opensearch_role.prometheus_exporter.role_name
  users     = [opensearch_user.monitoring.username]
}

# --- Audit logging (dynamic, stored in the security index) ----------------------------------
# opensearch.yml only sets the sink (plugins.security.audit.type: internal_opensearch).
resource "opensearch_audit_config" "this" {
  enabled = true

  audit {
    enable_rest                   = true
    disabled_rest_categories      = ["AUTHENTICATED", "GRANTED_PRIVILEGES"]
    enable_transport              = true
    disabled_transport_categories = ["AUTHENTICATED", "GRANTED_PRIVILEGES"]
    resolve_bulk_requests         = false
    log_request_body              = false
    resolve_indices               = true
    exclude_sensitive_headers     = true
    ignore_users                  = ["kibanaserver", "monitoring"]
    ignore_requests               = []
  }

  compliance {
    enabled               = true
    internal_config       = true # who changed the security configuration
    external_config       = false
    read_metadata_only    = true
    read_ignore_users     = ["kibanaserver", "monitoring"]
    write_metadata_only   = true
    write_log_diffs       = false
    write_ignore_users    = ["kibanaserver"]
    write_watched_indices = []
  }
}
