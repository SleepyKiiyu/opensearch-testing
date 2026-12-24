output "environment" { value = var.environment }
output "roles" {
  value = [opensearch_role.readonly_all.role_name, opensearch_role.dashboards_read_only.role_name,
  opensearch_role.logs_writer.role_name, opensearch_role.prometheus_exporter.role_name]
}
output "data_stream" { value = opensearch_data_stream.app_logs.name }
