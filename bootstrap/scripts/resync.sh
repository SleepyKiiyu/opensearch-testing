#!/usr/bin/env bash
# Terminate the running sync of an Application and start a new one on the latest commit.
# Why: a sync operation is pinned to the revision it started with; if it waits on a wave that
# can never become Healthy, newer commits (the fix) are not applied until it is terminated.
#   usage: resync.sh <app> [<app>...]
source "$(dirname "$0")/lib.sh"
for app in "$@"; do
  phase=$(k -n argocd get applications.argoproj.io "$app" -o jsonpath='{.status.operationState.phase}')
  if [[ "$phase" == Running ]]; then
    k -n argocd patch applications.argoproj.io "$app" --type merge -p '{"status":{"operationState":{"phase":"Terminating"}}}' >/dev/null
    for _ in $(seq 1 30); do
      [[ "$(k -n argocd get applications.argoproj.io "$app" -o jsonpath='{.status.operationState.phase}')" != Terminating ]] && break
      sleep 1
    done
    log "$app: running operation terminated"
  fi
  k -n argocd annotate applications.argoproj.io "$app" argocd.argoproj.io/refresh=hard --overwrite >/dev/null
  k -n argocd patch applications.argoproj.io "$app" --type merge \
    -p '{"operation":{"initiatedBy":{"username":"resync"},"sync":{"syncStrategy":{"hook":{}},"syncOptions":["CreateNamespace=true"]}}}' >/dev/null
  log "$app: new sync started"
done
