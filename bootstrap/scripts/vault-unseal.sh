#!/usr/bin/env bash
# Unseal every sealed Vault pod with 3 of the 5 key shares. Needed after each pod restart
# (e.g. after a Rancher Desktop restart). Order: vault-0 first, then the followers.
source "$(dirname "$0")/lib.sh"
INIT="$CONF/vault-init.json"
[[ -f "$INIT" ]] || die "$INIT not found (run make vault-init first)"
KEYS=$(python3 -c 'import json,sys;print(" ".join(json.load(open(sys.argv[1]))["unseal_keys_b64"][:3]))' "$INIT")

for pod in vault-0 vault-1 vault-2; do
  k -n vault wait "pod/$pod" --for=jsonpath='{.status.phase}'=Running --timeout=600s >/dev/null
  for _ in $(seq 1 30); do   # followers must first reach the leader (raft retry_join)
    st=$(k -n vault exec "$pod" -c vault -- vault status -format=json 2>/dev/null || true)
    if echo "$st" | grep -q '"sealed": false'; then log "$pod unsealed"; continue 2; fi
    if echo "$st" | grep -q '"initialized": true'; then break; fi
    sleep 3
  done
  for key in $KEYS; do
    k -n vault exec "$pod" -c vault -- vault operator unseal "$key" >/dev/null || true
  done
  for _ in $(seq 1 20); do
    k -n vault exec "$pod" -c vault -- vault status -format=json 2>/dev/null | grep -q '"sealed": false' && break
    sleep 3
  done
  k -n vault exec "$pod" -c vault -- vault status -format=json 2>/dev/null | grep -q '"sealed": false' \
    && log "$pod unsealed" || warn "$pod still sealed"
done
