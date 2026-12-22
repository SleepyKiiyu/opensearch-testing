#!/bin/sh
# Vault GitOps configuration - runs as an Argo CD PostSync Job after every sync.
# Idempotent. Inputs (rendered from values.yaml into /config):
#   policies/<name>.hcl   roles.txt (name|namespace|sa|policies)   secrets.txt (path|field|spec)
#   ldap.env + ldap-groups.txt (group|policies)
set -eu
CFG="${CONFIG_DIR:-/config}"
export VAULT_ADDR="${VAULT_ADDR:-https://vault-active.vault.svc:8200}"
export VAULT_CACERT=/ca/ca.crt
export HOME=/tmp
log() { echo "==> $*"; }

# Log in with this Job's ServiceAccount (role created once by `make vault-init`).
VAULT_TOKEN=$(vault write -field=token auth/kubernetes/login role=vault-gitops \
  jwt="$(cat /var/run/secrets/vault/token)")   # projected token, audience "vault"
export VAULT_TOKEN

# --- engines and audit -------------------------------------------------------
vault secrets list -format=json | grep -q '"secret/"' \
  || { vault secrets enable -path=secret -version=2 kv >/dev/null; log "kv-v2 enabled at secret/"; }
vault audit list -format=json 2>/dev/null | grep -q '"stdout/"' \
  || { vault audit enable -path=stdout file file_path=stdout >/dev/null; log "audit device: stdout"; }

# --- policies ----------------------------------------------------------------
for f in $CFG/policies/*.hcl; do
  n=$(basename "$f" .hcl)
  vault policy write "$n" "$f" >/dev/null && log "policy $n"
done

# --- Kubernetes auth roles -----------------------------------------------------
while IFS='|' read -r name ns sa pols; do
  [ -n "$name" ] || continue
  vault write "auth/kubernetes/role/$name" bound_service_account_names="$sa" \
    bound_service_account_namespaces="$ns" audience=vault policies="$pols" token_ttl=1h token_max_ttl=4h >/dev/null
  log "role $name -> $ns/$sa [$pols]"
done < $CFG/roles.txt

# --- secrets: create only what is missing, never overwrite -------------------
rand() { tr -dc 'A-Za-z0-9' </dev/urandom | head -c "$1"; }
for path in $(cut -d'|' -f1 $CFG/secrets.txt | sort -u); do
  exists=0
  vault kv metadata get -mount=secret "$path" >/dev/null 2>&1 && exists=1
  missing=""
  while IFS='|' read -r p field spec; do
    [ "$p" = "$path" ] || continue
    if [ "$exists" = 1 ] && vault kv get -mount=secret -field="$field" "$path" >/dev/null 2>&1; then
      continue
    fi
    case "$spec" in
      random:*) v=$(rand "${spec#random:}") ;;
      *)        v="$spec" ;;
    esac
    missing="$missing $field=$v"
  done < $CFG/secrets.txt
  if [ -z "$missing" ]; then
    log "secret $path: unchanged"
  elif [ "$exists" = 0 ]; then
    # shellcheck disable=SC2086  # values never contain spaces
    vault kv put -mount=secret -cas=0 "$path" $missing >/dev/null && log "secret $path: created"
  else
    # shellcheck disable=SC2086
    vault kv patch -mount=secret "$path" $missing >/dev/null && log "secret $path: missing fields added"
  fi
done

# --- human login through LDAP ------------------------------------------------
. $CFG/ldap.env
if [ "$LDAP_ENABLED" = "true" ]; then
  vault auth list -format=json | grep -q '"ldap/"' || vault auth enable ldap >/dev/null
  vault write auth/ldap/config \
    url="$LDAP_URL" \
    binddn="$(vault kv get -mount=secret -field=dn "$LDAP_BIND_SECRET")" \
    bindpass="$(vault kv get -mount=secret -field=password "$LDAP_BIND_SECRET")" \
    userdn="$LDAP_USERDN" userattr="$LDAP_USERATTR" \
    groupdn="$LDAP_GROUPDN" groupfilter="$LDAP_GROUPFILTER" groupattr="$LDAP_GROUPATTR" \
    certificate=@/ca/ca.crt insecure_tls=false starttls=false tls_min_version=tls13 tls_max_version=tls13 \
    token_ttl=8h token_max_ttl=12h >/dev/null
  while IFS='|' read -r group pols; do
    [ -n "$group" ] || continue
    vault write "auth/ldap/groups/$group" policies="$pols" >/dev/null && log "ldap group $group -> [$pols]"
  done < $CFG/ldap-groups.txt
  log "ldap auth configured ($LDAP_URL)"
fi
log "done"
