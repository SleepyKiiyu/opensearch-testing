# Values come from TF_VAR_* environment variables set by the Job (secrets from Vault via
# External Secrets, the rest from Helm values: opensearchConfig in values.yaml / envs/<env>).
variable "environment" { type = string }
variable "opensearch_url" { type = string }
variable "opensearch_version" { type = string }
variable "ca_file" {
  type    = string
  default = "/etc/sandbox-ca/ca.crt"
}
variable "admin_username" { type = string }
variable "admin_password" {
  type      = string
  sensitive = true
}
variable "app_writer_password" {
  type      = string
  sensitive = true
}
variable "monitoring_password" {
  type      = string
  sensitive = true
}
variable "retention_app_logs" { type = string }   # e.g. 3d
variable "retention_audit_logs" { type = string } # e.g. 7d
variable "rollover_min_size" { type = string }
variable "rollover_min_age" { type = string }
variable "snapshot_schedule" { type = string } # cron, UTC
variable "snapshot_keep" { type = number }
