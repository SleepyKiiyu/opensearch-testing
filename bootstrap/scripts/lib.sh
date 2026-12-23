# shellcheck shell=bash
# Shared helpers for the bootstrap / operations scripts.
set -euo pipefail

KCTX="${KCTX:-rancher-desktop}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CONF="${LAB_CONF:-$HOME/.config/opensearch-lab}"   # local secrets: never committed
WORK="$ROOT/.work"
mkdir -p "$WORK"
install -d -m 700 "$CONF"

k()    { kubectl --context "$KCTX" "$@"; }
h()    { helm --kube-context "$KCTX" "$@"; }
log()  { printf '\e[1;34m==>\e[0m %s\n' "$*"; }
warn() { printf '\e[1;33m!!\e[0m %s\n' "$*" >&2; }
die()  { printf '\e[1;31mxx\e[0m %s\n' "$*" >&2; exit 1; }

# random alphanumeric password (default 32 chars)
genpw() { LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c "${1:-32}"; }

# value from a JSON file in $CONF: jget <file> <key>
jget() { python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))[sys.argv[2]])' "$CONF/$1" "$2"; }

# Read "key: value" from argocd/root/values.yaml (git.repoURL, git.revision ...)
rootval() {
  python3 - "$ROOT/argocd/root/values.yaml" "$1" <<'PY'
import sys, re
path, key = sys.argv[1], sys.argv[2].split('.')
lines, stack = open(path).read().splitlines(), []
for l in lines:
    m = re.match(r'^(\s*)([A-Za-z0-9_-]+):\s*(.*?)\s*(#.*)?$', l)
    if not m: continue
    ind = len(m.group(1)) // 2
    stack = stack[:ind] + [m.group(2)]
    if stack == key: print(m.group(3).strip('"')); break
PY
}

PF_PIDS=()
# pf <namespace> <svc/name> <local:remote>: background port-forward, closed on exit
pf() {
  kubectl --context "$KCTX" -n "$1" port-forward "$2" "$3" >/dev/null 2>&1 &
  PF_PIDS+=($!)
  local port="${3%%:*}"
  for _ in $(seq 1 40); do
    (exec 3<>"/dev/tcp/127.0.0.1/$port") 2>/dev/null && return 0
    sleep 0.5
  done
  die "port-forward $2 ($3) did not come up"
}
pf_cleanup() { for p in "${PF_PIDS[@]}"; do kill "$p" 2>/dev/null || true; done; }
trap pf_cleanup EXIT

[[ "$(kubectl config get-contexts -o name)" == *"$KCTX"* ]] || die "kube context $KCTX not found"
