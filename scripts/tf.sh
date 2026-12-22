#!/usr/bin/env bash
# Run terraform with port-forwards to Vault + OpenSearch and the lab CA extracted.
set -euo pipefail
source "$(dirname "$0")/lib.sh"
ca_file >/dev/null
pf vault svc/vault 8200:8200
pf opensearch svc/opensearch 9200:9200
cd "$ROOT/terraform"
VAULT_ADDR=http://127.0.0.1:8200 VAULT_TOKEN=root terraform "$@"
