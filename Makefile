# OpenSearch production-grade lab - entry points. Everything is pinned to the rancher-desktop context.
# After `make bootstrap`, Argo CD deploys everything from Git: change files, commit, `make push`.
KCTX ?= rancher-desktop
K    := kubectl --context $(KCTX)
ENV  ?= test
NS   := opensearch-$(ENV)
export KCTX ENV

.PHONY: help bootstrap push status apps resync os-api os-health os-curl restore-drill argocd-password vault-init vault-unseal vault-status \
        os-api os-shell os-health dashboards-restart rolling-restart helm-deps lint template

help: ## Show targets
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  %-20s %s\n", $$1, $$2}'

# ---------------------------------------------------------------- bootstrap / GitOps
bootstrap: ## One-time: Gitea + push + Argo CD + root Application
	bootstrap/scripts/bootstrap.sh

push: ## Push the current branch to Gitea and refresh Argo CD
	bootstrap/scripts/push.sh

apps: ## Argo CD applications (sync + health)
	@$(K) -n argocd get applications.argoproj.io -o custom-columns='NAME:.metadata.name,WAVE:.metadata.annotations.argocd\.argoproj\.io/sync-wave,SYNC:.status.sync.status,HEALTH:.status.health.status,MESSAGE:.status.operationState.message' | sort -k2 -n

status: apps ## Applications + pods that are not Running/Completed
	@echo; $(K) get pods -A --no-headers | grep -v -E 'Running|Completed' || echo "all pods Running/Completed"

resync: ## Terminate a stuck sync and resync on the latest commit: make resync APP=name
	bootstrap/scripts/resync.sh $(APP)

argocd-password: ## Initial Argo CD admin password (break-glass account)
	@$(K) -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo

# ---------------------------------------------------------------- Vault
vault-init: ## One-time: init + unseal Vault, create the GitOps bootstrap role
	bootstrap/scripts/vault-init.sh

vault-unseal: ## Unseal every sealed Vault pod (after a pod / Rancher Desktop restart)
	bootstrap/scripts/vault-unseal.sh

vault-status: ## Seal status + Raft peers
	@for p in vault-0 vault-1 vault-2; do printf "%s: " $$p; $(K) -n vault exec $$p -c vault -- vault status -format=json 2>/dev/null | python3 -c 'import json,sys;d=json.load(sys.stdin);print("initialized=%s sealed=%s ha_mode=%s" % (d["initialized"],d["sealed"],d.get("ha_mode")))' || echo unreachable; done

vault-root-token: ## Print the root token (break-glass only)
	@python3 -c 'import json,os;print(json.load(open(os.path.expanduser("~/.config/opensearch-lab/vault-init.json")))["root_token"])'

# ---------------------------------------------------------------- OpenSearch operations (ENV=test|prod)
os-api: ## Port-forward the OpenSearch REST API of ENV to localhost:9200
	bootstrap/scripts/os.sh api $(ENV)

os-health: ## Cluster health, nodes and non-started shards of ENV
	bootstrap/scripts/os.sh health $(ENV)

os-curl: ## Call the REST API of ENV as admin: make os-curl ENV=test P=/_cat/indices?v
	bootstrap/scripts/os.sh curl $(ENV) '$(P)'

restore-drill: ## Snapshot -> delete -> restore -> verify on ENV
	bootstrap/scripts/os.sh restore-drill $(ENV)

rolling-restart: ## GitOps rolling restart of ENV: new node pool annotation lab/restarted-at in envs/ENV/values.yaml, commits, pushes
	sed -i -E 's|^( *lab/restarted-at:) .*|\1 "$(shell date -u +%Y-%m-%dT%H:%M:%SZ)"|' envs/$(ENV)/values.yaml
	git add envs/$(ENV)/values.yaml && git commit -q -m "ops: rolling restart of $(ENV)" && bootstrap/scripts/push.sh
	@echo "Watch: kubectl -n $(NS) get events --field-selector involvedObject.name=$(ENV)-opensearch -w"

dashboards-restart: ## Restart OpenSearch Dashboards of ENV
	$(K) -n $(NS) rollout restart deploy/$(ENV)-opensearch-dashboards
	$(K) -n $(NS) rollout status deploy/$(ENV)-opensearch-dashboards --timeout=300s

helm-deps: ## Build Helm dependencies of every local chart (for local helm template/lint)
	@for c in charts/lib charts/platform/* charts/product/*; do [ -f $$c/Chart.yaml ] && helm dependency build $$c >/dev/null && echo "deps ok: $$c"; done; true

lint: helm-deps ## helm lint every local chart; render the OpenSearch chart for every group (envs/*)
	@for c in argocd/* charts/platform/* charts/product/*; do [ -f $$c/Chart.yaml ] && [ $$c != charts/product/opensearch-cluster ] && { helm lint $$c --quiet >/dev/null && echo "lint ok: $$c" || echo "LINT FAILED: $$c"; }; done; true
	@for e in $$(ls envs); do $(MAKE) -s template ENV=$$e >/dev/null && echo "render ok: opensearch-cluster ENV=$$e" || echo "RENDER FAILED: opensearch-cluster ENV=$$e"; done

template: ## Render the OpenSearch chart of ENV like Argo CD does (release <ENV>-opensearch, envs/ENV/values.yaml)
	@helm template $(ENV)-opensearch charts/product/opensearch-cluster -n $(NS) \
	  -f charts/product/opensearch-cluster/values.yaml -f envs/$(ENV)/values.yaml
