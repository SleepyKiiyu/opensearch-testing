# =============================================================================================
# Data stream, index template, ISM (index lifecycle) and snapshot management.
# =============================================================================================

# OpenSearch adds a default "retry" block to every ISM action: spelling it out avoids a
# permanent Terraform diff.
locals {
  ism_retry = { count = 3, backoff = "exponential", delay = "1m" }
}

# --- app-logs: hot (rollover) -> delete -----------------------------------------------------
resource "opensearch_ism_policy" "app_logs" {
  policy_id = "app-logs"
  body = jsonencode({
    policy = {
      description   = "app-logs data stream: rollover at ${var.rollover_min_size} or ${var.rollover_min_age}, delete after ${var.retention_app_logs}"
      default_state = "hot"
      states = [
        {
          name = "hot"
          actions = [{
            # copy_alias = false is OpenSearch's default, spelled out to avoid a permanent diff
            rollover = { min_size = var.rollover_min_size, min_index_age = var.rollover_min_age, copy_alias = false }
            retry    = local.ism_retry
          }]
          transitions = [{ state_name = "delete", conditions = { min_index_age = var.retention_app_logs } }]
        },
        {
          name        = "delete"
          actions     = [{ delete = {}, retry = local.ism_retry }]
          transitions = []
        }
      ]
      # For data streams the template matches the STREAM name (its backing indices get the policy)
      ism_template = [{ index_patterns = ["app-logs*"], priority = 100 }]
    }
  })
}

# --- security audit log indices: delete after retention -----------------------------------
resource "opensearch_ism_policy" "audit_logs" {
  policy_id = "security-auditlog"
  body = jsonencode({
    policy = {
      description   = "security-auditlog-*: delete after ${var.retention_audit_logs}"
      default_state = "keep"
      states = [
        {
          name        = "keep"
          actions     = []
          transitions = [{ state_name = "delete", conditions = { min_index_age = var.retention_audit_logs } }]
        },
        {
          name        = "delete"
          actions     = [{ delete = {}, retry = local.ism_retry }]
          transitions = []
        }
      ]
      ism_template = [{ index_patterns = ["security-auditlog-*"], priority = 100 }]
    }
  })
  # The first ISM policy creates the .opendistro-ism-config system index: create policies one
  # after the other, otherwise two parallel creations race ("resource_already_exists_exception").
  depends_on = [opensearch_ism_policy.app_logs]
}

# --- index template (data stream) + the data stream itself ---------------------------------
resource "opensearch_composable_index_template" "app_logs" {
  name = "app-logs"
  body = jsonencode({
    index_patterns = ["app-logs*"]
    data_stream    = {}
    priority       = 200
    template = {
      settings = {
        "index.number_of_shards"   = 1
        "index.number_of_replicas" = 1 # 1 copy on another node: survives one node loss
        "index.refresh_interval"   = "5s"
      }
      mappings = {
        dynamic = "strict" # unknown fields are rejected, not guessed
        properties = {
          "@timestamp" = { type = "date" }
          level        = { type = "keyword" }
          service      = { type = "keyword" }
          message      = { type = "text" }
          trace_id     = { type = "keyword" }
          environment  = { type = "keyword" }
          host         = { type = "keyword" }
          http = {
            properties = {
              status     = { type = "short" }
              latency_ms = { type = "float" }
            }
          }
        }
      }
    }
  })
}

resource "opensearch_data_stream" "app_logs" {
  name       = "app-logs"
  depends_on = [opensearch_composable_index_template.app_logs, opensearch_ism_policy.app_logs]
}

# --- Snapshot Management: scheduled snapshots to the "snapshots" repository (SeaweedFS) ----
# The repository itself is registered by the operator (general.snapshotRepositories).
resource "opensearch_sm_policy" "snapshots" {
  policy_name = "scheduled-snapshots"
  body = jsonencode({
    description = "Snapshots ${var.snapshot_schedule} (UTC), keep ${var.snapshot_keep}"
    enabled     = true
    creation = {
      schedule   = { cron = { expression = var.snapshot_schedule, timezone = "UTC" } }
      time_limit = "1h"
    }
    deletion = {
      schedule   = { cron = { expression = var.snapshot_schedule, timezone = "UTC" } }
      condition  = { max_count = var.snapshot_keep, min_count = 1 }
      time_limit = "1h"
    }
    snapshot_config = {
      repository           = "snapshots"
      indices              = "*"
      ignore_unavailable   = true
      include_global_state = true
      partial              = false
      date_format          = "yyyy-MM-dd-HH-mm"
    }
  })
}

# --- Dynamic cluster settings (persistent, no restart) -------------------------------------
resource "opensearch_cluster_settings" "this" {
  cluster_max_shards_per_node                             = 1000
  cluster_routing_allocation_cluster_concurrent_rebalance = 2
  action_destructive_requires_name                        = true
}
