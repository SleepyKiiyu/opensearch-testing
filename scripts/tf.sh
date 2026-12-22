#!/usr/bin/env bash
# Run terraform for one environment: Terraform workspace = environment name,
# port-forwards to Vault + <env>-opensearch, lab CA extracted.
set -euo pipefail
source "$(dirname "$0")/lib.sh"
ca_file >/dev/null
pf vault svc/vault 8200:8200
pf "$NS" "svc/$NAME" 9200:9200
cd "$ROOT/terraform"
export VAULT_ADDR=http://127.0.0.1:8200 VAULT_TOKEN=root
terraform workspace select -or-create "$LAB_ENV" >/dev/null
terraform "$@"
