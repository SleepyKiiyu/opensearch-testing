variable "vault_addr" {
  description = "Vault address (make tf-* port-forwards vault to 8200). Token comes from VAULT_TOKEN."
  type        = string
  default     = "http://127.0.0.1:8200"
}

variable "opensearch_url" {
  description = "OpenSearch REST endpoint (make tf-* port-forwards the cluster service to 9200)"
  type        = string
  default     = "https://localhost:9200"
}

variable "ca_file" {
  description = "Lab CA certificate used to verify the OpenSearch HTTP certificate"
  type        = string
  default     = "../.work/ca.crt"
}
