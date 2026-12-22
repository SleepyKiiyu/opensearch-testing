output "roles" {
  value = [opensearch_role.logs_reader.role_name, opensearch_role.logs_writer.role_name]
}

output "index" {
  value = opensearch_index.app_logs.name
}

output "environment" {
  value = local.environment
}
