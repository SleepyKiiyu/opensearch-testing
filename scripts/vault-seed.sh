#!/usr/bin/env bash
# Configure Vault (dev mode) and store the lab secrets. Idempotent.
# Vault dev mode keeps everything in memory: after a Vault pod restart, re-run this.
# Values are recovered from the Kubernetes Secrets ESO synced earlier (so running
# OpenSearch/LDAP keep working); only missing values are generated.
set -euo pipefail
source "$(dirname "$0")/lib.sh"

gen() { openssl rand -base64 32 | tr -dc 'A-Za-z0-9' | head -c 24; }
# from_k8s <ns> <secret> <key>  -- prints value or nothing
from_k8s() { "${K[@]}" -n "$1" get secret "$2" -o "jsonpath={.data.$3}" 2>/dev/null | base64 -d 2>/dev/null || true; }
# val <vault path> <field> <ns> <secret> <key>
val() {
  local v
  v=$(vault kv get -field="$2" "secret/$1" 2>/dev/null || true)
  [[ -z "$v" ]] && v=$(from_k8s "$3" "$4" "$5")
  [[ -z "$v" ]] && v=$(gen)
  printf '%s' "$v"
}

echo "==> environment '$LAB_ENV' secrets (KV v2 at secret/$VPATH/)"
vault kv put "secret/$VPATH/admin" username=admin \
  password="$(val "$VPATH/admin" password "$NS" "$NAME-admin-credentials" password)" >/dev/null
vault kv put "secret/$VPATH/dashboards" username=kibanaserver \
  password="$(val "$VPATH/dashboards" password "$NS" "$NAME-dashboards-credentials" password)" >/dev/null
vault kv put "secret/$VPATH/app-writer" username=app-writer \
  password="$(val "$VPATH/app-writer" password none none none)" >/dev/null

echo "==> shared LDAP secrets (secret/ldap/)"
vault kv put secret/ldap/admin dn=cn=admin,dc=lab,dc=local \
  password="$(val ldap/admin password ldap openldap-env LDAP_ADMIN_PASSWORD)" >/dev/null
vault kv put secret/ldap/bind dn=cn=opensearch-bind,dc=lab,dc=local \
  password="$(val ldap/bind password ldap openldap-env LDAP_READONLY_USER_PASSWORD)" >/dev/null
vault kv put secret/ldap/users \
  alice="$(val ldap/users alice ldap openldap-bootstrap alice)" \
  bob="$(val ldap/users bob ldap openldap-bootstrap bob)" >/dev/null

echo "==> policy + Kubernetes auth for External Secrets Operator"
vault policy write external-secrets - >/dev/null <<'POL'
path "secret/data/*"     { capabilities = ["read"] }
path "secret/metadata/*" { capabilities = ["read", "list"] }
POL
vault auth list -format=json | grep -q '"kubernetes/"' || vault auth enable kubernetes >/dev/null
vault write auth/kubernetes/config kubernetes_host=https://kubernetes.default.svc >/dev/null
vault write auth/kubernetes/role/external-secrets \
  bound_service_account_names=external-secrets \
  bound_service_account_namespaces=external-secrets \
  policies=external-secrets ttl=1h >/dev/null

echo "==> done"; vault kv list secret/ ; vault kv list "secret/$VPATH"; vault kv list secret/ldap
