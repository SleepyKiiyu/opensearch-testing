#!/usr/bin/env bash
# Initialise + unseal Vault (HA Raft, 3 pods) and create the single bootstrap role used by
# the GitOps Job. Run once after the "vault" Application is deployed; idempotent.
#   Unseal keys + root token -> ~/.config/opensearch-lab/vault-init.json (chmod 600, never in Git).
#   In production: auto-unseal with a cloud KMS / HSM and revoke the root token (see docs/vault.md).
source "$(dirname "$0")/lib.sh"
INIT="$CONF/vault-init.json"
vx() { k -n vault exec "$1" -c vault -- "${@:2}"; }

log "Waiting for vault-0 to run"
k -n vault wait pod/vault-0 --for=jsonpath='{.status.phase}'=Running --timeout=600s >/dev/null

if vx vault-0 vault status -format=json 2>/dev/null | grep -q '"initialized": true'; then
  log "Vault already initialised"
  [[ -f "$INIT" ]] || die "Vault is initialised but $INIT is missing: cannot unseal"
else
  log "vault operator init (5 key shares, threshold 3)"
  ( umask 077; vx vault-0 vault operator init -key-shares=5 -key-threshold=3 -format=json > "$INIT" )
  chmod 600 "$INIT"
fi

"$(dirname "$0")/vault-unseal.sh"

ROOT_TOKEN=$(jget vault-init.json root_token)
vr() { k -n vault exec -i vault-0 -c vault -- env VAULT_TOKEN="$ROOT_TOKEN" vault "$@"; }

log "Kubernetes auth + bootstrap role vault-gitops (root token used only here)"
vr auth list -format=json | grep -q '"kubernetes/"' || vr auth enable kubernetes >/dev/null
vr write auth/kubernetes/config kubernetes_host=https://kubernetes.default.svc >/dev/null
vr policy write vault-gitops - >/dev/null <<'HCL'
# What the GitOps Job may do: manage policies, auth methods/roles, mounts, audit,
# and create (never delete) secrets.
path "sys/policies/acl/*" { capabilities = ["create", "read", "update", "delete", "list"] }
path "sys/auth"           { capabilities = ["read"] }
path "sys/auth/*"         { capabilities = ["create", "read", "update", "sudo"] }
path "auth/*"             { capabilities = ["create", "read", "update", "delete", "list"] }
path "sys/mounts"         { capabilities = ["read"] }
path "sys/mounts/*"       { capabilities = ["create", "read", "update"] }
path "sys/audit"          { capabilities = ["read", "sudo"] }
path "sys/audit/*"        { capabilities = ["create", "update", "sudo"] }
path "secret/data/*"      { capabilities = ["create", "read", "update", "patch"] }
path "secret/metadata/*"  { capabilities = ["read", "list"] }
HCL
vr write auth/kubernetes/role/vault-gitops bound_service_account_names=vault-gitops \
  bound_service_account_namespaces=vault audience=vault policies=vault-gitops token_ttl=15m >/dev/null

log "Triggering an Argo CD sync of 'vault' (runs the vault-gitops PostSync Job)"
k -n argocd patch applications.argoproj.io vault --type merge \
  -p '{"operation":{"initiatedBy":{"username":"vault-init"},"sync":{"syncStrategy":{"hook":{}}}}}' >/dev/null || true
log "Done. Keys: $INIT (keep it safe: it can unseal and fully control Vault)"
