# ---------------------------------------------------------------------------
# ISM (index state management) policy: hot -> delete after 7 days
# ---------------------------------------------------------------------------
resource "opensearch_ism_policy" "app_logs" {
  policy_id = "app-logs-retention"
  body = jsonencode({
    policy = {
      description   = "app-logs: keep 7 days then delete"
      default_state = "hot"
      states = [
        {
          name    = "hot"
          actions = []
          transitions = [
            { state_name = "delete", conditions = { min_index_age = "7d" } }
          ]
        },
        {
          name = "delete"
          # retry block spelled out = OpenSearch's default; avoids a perpetual diff
          actions     = [{ delete = {}, retry = { count = 3, backoff = "exponential", delay = "1m" } }]
          transitions = []
        }
      ]
      ism_template = [
        { index_patterns = ["app-logs-*"], priority = 100 }
      ]
    }
  })
}

# ---------------------------------------------------------------------------
# Index template + first index
# ---------------------------------------------------------------------------
resource "opensearch_composable_index_template" "app_logs" {
  name = "app-logs"
  body = jsonencode({
    index_patterns = ["app-logs-*"]
    priority       = 100
    template = {
      settings = {
        "index.number_of_shards"   = 1
        "index.number_of_replicas" = 1
      }
      mappings = {
        properties = {
          "@timestamp" = { type = "date" }
          level        = { type = "keyword" }
          service      = { type = "keyword" }
          message      = { type = "text" }
        }
      }
    }
  })
}

resource "opensearch_index" "app_logs" {
  name               = "app-logs-default"
  number_of_shards   = "1"
  number_of_replicas = "1"
  force_destroy      = true
  # mappings come from the template
  lifecycle {
    ignore_changes = [mappings]
  }

  depends_on = [
    opensearch_composable_index_template.app_logs,
    opensearch_ism_policy.app_logs,
  ]
}
