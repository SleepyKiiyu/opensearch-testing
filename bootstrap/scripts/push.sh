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

# Argo CD's Git client only understands SHA-1 repositories. If this repository uses SHA-256
# object IDs, publish a deterministic SHA-1 copy of the branch (same commits, authors, dates,
# content - only the IDs differ) instead of rewriting the local repository.
SRC=(-C "$ROOT")
if [[ "$(git -C "$ROOT" rev-parse --show-object-format)" != sha1 ]]; then
  MIRROR="$WORK/gitea-mirror.git"
  [[ -d "$MIRROR" ]] || git init -q --bare --object-format=sha1 "$MIRROR"
  git -C "$ROOT" fast-export --signed-tags=strip --tag-of-filtered-object=drop "refs/heads/$BRANCH" \
    | git --git-dir="$MIRROR" fast-import --quiet --force
  SRC=(--git-dir="$MIRROR")
fi
git "${SRC[@]}" -c http.extraHeader="Authorization: Basic $AUTH" \
  push --quiet --force "http://127.0.0.1:13000/$ORG/$REPO.git" "$BRANCH:$BRANCH"
log "pushed $BRANCH ($(git -C "$ROOT" rev-parse --short HEAD)) to gitea $ORG/$REPO"

if k -n argocd get applications.argoproj.io -o name >/dev/null 2>&1; then
  for app in $(k -n argocd get applications.argoproj.io -o name); do
    k -n argocd annotate "$app" argocd.argoproj.io/refresh=normal --overwrite >/dev/null
  done
  log "Argo CD refresh requested"
fi
