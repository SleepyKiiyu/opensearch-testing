# shellcheck shell=bash
# Shared helpers. Always targets the Rancher Desktop context, never the current one.
KCTX="${KCTX:-rancher-desktop}"
K=(kubectl --context "$KCTX")
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$ROOT/.work"
mkdir -p "$WORK"

PF_PIDS=()
# pf <namespace> <svc/name> <local:remote> -- background port-forward, cleaned up on exit
pf() {
  "${K[@]}" -n "$1" port-forward "$2" "$3" >/dev/null 2>&1 &
  PF_PIDS+=($!)
  local port="${3%%:*}"
  for _ in $(seq 1 30); do
    (exec 3<>"/dev/tcp/127.0.0.1/$port") 2>/dev/null && return 0
    sleep 0.5
  done
  echo "port-forward $2 ($3) did not come up" >&2; return 1
}
pf_cleanup() { for p in "${PF_PIDS[@]}"; do kill "$p" 2>/dev/null || true; done; }
trap pf_cleanup EXIT

# vault <args...> -- run the vault CLI inside the dev pod as root
vault() { "${K[@]}" -n vault exec -i vault-0 -- env VAULT_TOKEN=root vault "$@"; }

# CA bundle for clients outside the cluster
ca_file() {
  "${K[@]}" -n opensearch get secret opensearch-http-tls -o jsonpath='{.data.ca\.crt}' | base64 -d > "$WORK/ca.crt"
  echo "$WORK/ca.crt"
}
