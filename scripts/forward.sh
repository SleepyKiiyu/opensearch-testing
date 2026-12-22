#!/usr/bin/env bash
# Open Dashboards, OpenSearch (of one environment) and Vault on localhost until Ctrl-C.
# Each port-forward restarts automatically if it drops (pod restart, idle timeout...).
set -uo pipefail
source "$(dirname "$0")/lib.sh"

forward() { # <namespace> <service> <port>
  while true; do
    kubectl --context "$KCTX" -n "$1" port-forward "svc/$2" "$3:$3" >/dev/null 2>&1
    sleep 2
  done &
}

trap 'kill $(jobs -p) 2>/dev/null; pkill -P $$ 2>/dev/null; echo; echo "port-forwards closed"; exit 0' INT TERM EXIT

forward "$NS"  "$NAME-dashboards" 5601
forward "$NS"  "$NAME"            9200
forward vault  vault              8200

cat <<MSG
  Environment $LAB_ENV ($NAME)
  Dashboards  https://localhost:5601   (alice / bob via LDAP, or admin)
  OpenSearch  https://localhost:9200
  Vault       http://localhost:8200    (token: root)

  Passwords: kubectl -n vault exec vault-0 -- env VAULT_TOKEN=root vault kv get secret/ldap/users
             kubectl -n vault exec vault-0 -- env VAULT_TOKEN=root vault kv get secret/$VPATH/admin
  Ctrl-C to stop.
MSG
wait
