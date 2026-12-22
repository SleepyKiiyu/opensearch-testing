#!/usr/bin/env bash
# Push the current branch to the in-cluster Gitea (through a port-forward), then ask
# Argo CD to refresh every Application. Credentials are passed per command, never stored in .git/config.
source "$(dirname "$0")/lib.sh"

ORG=$(rootval git.org); REPO=$(rootval git.repo); REVISION=$(rootval git.revision)
BRANCH=$(git -C "$ROOT" rev-parse --abbrev-ref HEAD)
[[ "$BRANCH" == "$REVISION" ]] || warn "current branch '$BRANCH' != git.revision '$REVISION' (Argo CD follows $REVISION)"

GU=$(jget gitea-admin.json username); GP=$(jget gitea-admin.json password)
pf gitea svc/gitea-http 13000:3000
AUTH=$(printf '%s:%s' "$GU" "$GP" | base64 -w0)
git -C "$ROOT" -c http.extraHeader="Authorization: Basic $AUTH" \
  push --quiet "http://127.0.0.1:13000/$ORG/$REPO.git" "$BRANCH:$BRANCH"
log "pushed $BRANCH ($(git -C "$ROOT" rev-parse --short HEAD)) to gitea $ORG/$REPO"

if k -n argocd get applications.argoproj.io -o name >/dev/null 2>&1; then
  for app in $(k -n argocd get applications.argoproj.io -o name); do
    k -n argocd annotate "$app" argocd.argoproj.io/refresh=normal --overwrite >/dev/null
  done
  log "Argo CD refresh requested"
fi
