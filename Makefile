# OpenSearch lab on Rancher Desktop. Every command is pinned to the rancher-desktop context.
KCTX ?= rancher-desktop
K    := kubectl --context $(KCTX)
H    := helm --kube-context $(KCTX)

CERT_MANAGER_VERSION := v1.22.0
VAULT_CHART_VERSION  := 0.35.0
ESO_CHART_VERSION    := 3.0.0
OPERATOR_VERSION     := 3.0.14

# Environment: "environment:" from the chart values, overridable: make opensearch ENV=dev
CHART  := charts/opensearch-env
ENV    ?= $(shell awk '/^environment:/{print $$2}' $(CHART)/values.yaml)
NS     := $(shell awk '/^namespace:/{print $$2}' $(CHART)/values.yaml)
NAME   := $(ENV)-opensearch
SEL    := lab/environment=$(ENV)
# scripts read the environment from these
export LAB_ENV := $(ENV)
export KCTX

.PHONY: help up repos cert-manager vault vault-seed eso ldap operator opensearch wait \
        vault-restore env-down tf-init tf-plan tf-apply tf-destroy smoke status forward dashboards api vault-ui ldap-search down

help: ## Show targets
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  %-14s %s\n", $$1, $$2}'

up: repos cert-manager vault eso vault-seed ldap operator opensearch wait tf-apply smoke ## Build the whole lab

repos: ## Add/refresh Helm repositories
	$(H) repo add jetstack https://charts.jetstack.io --force-update >/dev/null
	$(H) repo add hashicorp https://helm.releases.hashicorp.com --force-update >/dev/null
	$(H) repo add external-secrets https://charts.external-secrets.io --force-update >/dev/null
	$(H) repo add opensearch-operator https://opensearch-project.github.io/opensearch-k8s-operator/ --force-update >/dev/null
	$(H) repo update >/dev/null

cert-manager: ## Install cert-manager + lab CA (ClusterIssuer lab-ca)
	$(H) upgrade --install cert-manager jetstack/cert-manager -n cert-manager --create-namespace \
	  --version $(CERT_MANAGER_VERSION) --set crds.enabled=true --wait
	$(K) apply -f k8s/cert-manager/ca.yaml
	$(K) -n cert-manager wait certificate/lab-root-ca --for=condition=Ready --timeout=120s

vault: ## Install Vault (dev mode)
	$(H) upgrade --install vault hashicorp/vault -n vault --create-namespace \
	  --version $(VAULT_CHART_VERSION) -f k8s/vault/values.yaml --wait
	$(K) -n vault wait pod/vault-0 --for=condition=Ready --timeout=180s

vault-seed: ## Configure Vault auth/policies + store lab/<env> secrets (re-run after a Vault restart)
	scripts/vault-seed.sh

vault-restore: vault-seed tf-apply ## After a Vault pod restart: re-seed + push the new app-writer password

eso: ## Install External Secrets Operator + ClusterSecretStore "vault"
	$(H) upgrade --install external-secrets external-secrets/external-secrets -n external-secrets --create-namespace \
	  --version $(ESO_CHART_VERSION) --wait
	$(K) apply -f k8s/external-secrets/cluster-secret-store.yaml

ldap: ## Deploy OpenLDAP (users/groups/passwords from Vault)
	$(K) apply -f k8s/namespaces.yaml
	$(K) apply -f k8s/ldap/externalsecrets.yaml
	$(K) -n ldap wait externalsecret --all --for=condition=Ready --timeout=180s
	$(K) apply -f k8s/ldap/openldap.yaml
	$(K) -n ldap rollout status deploy/openldap --timeout=180s

operator: ## Install the OpenSearch operator
	$(H) upgrade --install opensearch-operator opensearch-operator/opensearch-operator -n opensearch-operator \
	  --create-namespace --version $(OPERATOR_VERSION) --wait

opensearch: ## Helm chart charts/opensearch-env -> release <env>-opensearch (certs, secrets, cluster, Dashboards)
	$(K) apply -f k8s/namespaces.yaml
	$(H) upgrade --install $(NAME) $(CHART) -n $(NS) --set environment=$(ENV)
	$(K) -n $(NS) wait certificate -l $(SEL) --for=condition=Ready --timeout=120s
	$(K) -n $(NS) wait externalsecret -l $(SEL) --for=condition=Ready --timeout=180s

env-down: ## Remove ONE environment (release, PVCs, Terraform workspace state) - make env-down ENV=x
	-$(H) uninstall $(NAME) -n $(NS) --wait
	-$(K) -n $(NS) delete pvc -l opensearch.org/opensearch-cluster=$(NAME)
	rm -f terraform/terraform.tfstate.d/$(ENV)/terraform.tfstate terraform/terraform.tfstate.d/$(ENV)/terraform.tfstate.backup

wait: ## Wait until <env>-opensearch is green and its Dashboards is up
	@echo "waiting for OpenSearch to become green (first start takes a few minutes)..."
	@for i in $$(seq 1 120); do \
	  s=$$($(K) -n $(NS) get opensearchclusters.opensearch.org $(NAME) -o jsonpath='{.status.health}' 2>/dev/null); \
	  [ "$$s" = "green" ] && break; sleep 10; done
	$(K) -n $(NS) get opensearchclusters.opensearch.org $(NAME)
	$(K) -n $(NS) rollout status deploy/$(NAME)-dashboards --timeout=600s

tf-init: ## terraform init
	cd terraform && terraform init -upgrade

tf-plan: tf-init ## terraform plan in workspace <env> (roles, mappings, users, ISM, templates)
	scripts/tf.sh plan

tf-apply: tf-init ## terraform apply in workspace <env>
	scripts/tf.sh apply -auto-approve

tf-destroy: ## terraform destroy
	scripts/tf.sh destroy -auto-approve

smoke: ## End-to-end checks (TLS, LDAP users, roles, Dashboards login, no TF drift)
	scripts/smoke.sh

status: ## Overview of the lab
	$(K) get pods -n cert-manager
	$(K) get pods -n vault
	$(K) get pods -n external-secrets
	$(K) get pods -n opensearch-operator
	$(K) get pods -n ldap
	$(H) list -n $(NS)
	$(K) -n $(NS) get opensearchclusters.opensearch.org,pods,certificate,externalsecret

forward: ## Open <env> Dashboards :5601, OpenSearch :9200 and Vault :8200 until Ctrl-C
	scripts/forward.sh

dashboards: ## Port-forward Dashboards -> https://localhost:5601
	$(K) -n $(NS) port-forward svc/$(NAME)-dashboards 5601:5601

api: ## Port-forward OpenSearch REST -> https://localhost:9200
	$(K) -n $(NS) port-forward svc/$(NAME) 9200:9200

vault-ui: ## Port-forward Vault -> http://localhost:8200 (token: root)
	$(K) -n vault port-forward svc/vault 8200:8200

ldap-search: ## Dump LDAP users/groups (bound as the OpenSearch bind user)
	$(K) -n ldap exec deploy/openldap -- sh -c 'ldapsearch -x -LLL -H ldap://localhost -D cn=opensearch-bind,dc=lab,dc=local -w "$$LDAP_READONLY_USER_PASSWORD" -b dc=lab,dc=local dn member'

down: ## Remove everything from the cluster (keeps Rancher Desktop itself)
	-$(H) uninstall $(NAME) -n $(NS) --wait
	-$(K) delete ns opensearch ldap --wait=true
	-$(H) uninstall opensearch-operator -n opensearch-operator
	-$(H) uninstall external-secrets -n external-secrets
	-$(H) uninstall vault -n vault
	-$(K) delete -f k8s/cert-manager/ca.yaml
	-$(H) uninstall cert-manager -n cert-manager
	-$(K) delete ns opensearch-operator external-secrets vault cert-manager
	rm -f terraform/terraform.tfstate.d/*/terraform.tfstate terraform/terraform.tfstate.d/*/terraform.tfstate.backup
