# Terraform inside the cluster (OpenSearch configuration as code)

Code: [`charts/product/opensearch-cluster/files/terraform/`](../charts/product/opensearch-cluster/files/terraform/) ·
Kubernetes objects: [`templates/terraform.yaml`](../charts/product/opensearch-cluster/templates/terraform.yaml)

Docs: [OpenSearch provider 2.6.0](https://registry.terraform.io/providers/opensearch-project/opensearch/2.6.0/docs) ·
[kubernetes backend](https://developer.hashicorp.com/terraform/language/backend/kubernetes)

## Why inside the cluster

The OpenSearch REST API has no ingress. A Job in the environment's namespace reaches it through
its Service (`https://<env>-opensearch.opensearch-<env>.svc:9200`), verifies TLS with the lab CA,
and needs no laptop, VPN or exposed port. Argo CD runs it as a **PostSync hook**: after every sync,
once every resource — the OpenSearch cluster included (custom health check: RUNNING + green) — is Healthy.

```
Argo CD sync ─► resources Healthy ─► PostSync wave 1: Job <env>-opensearch-terraform-apply
                                                       terraform init  (backend kubernetes, namespace opensearch-<env>)
                                                       terraform apply -auto-approve
                                   ─► PostSync wave 2: Job <env>-opensearch-tests (access-control tests)
CronJob <env>-opensearch-terraform-drift (hourly): terraform plan -detailed-exitcode -lock=false
```

## What it manages

| File | Resources |
|---|---|
| `security.tf` | roles `readonly_all`, `dashboards_read_only`, `logs_writer`, `prometheus_exporter` · users `app-writer`, `monitoring` · role mappings `all_access`, `kibana_user`, `readonly_all`, `dashboards_read_only`, `logs_writer`, `prometheus_exporter` · audit configuration |
| `indices.tf` | ISM policies `app-logs`, `security-auditlog` · composable template `app-logs` (data stream, strict mapping) · data stream `app-logs` · Snapshot Management policy `scheduled-snapshots` · dynamic cluster settings |
| `variables.tf` | inputs (environment, URLs, passwords, retention, rollover, snapshot schedule) |

Inputs come from `TF_VAR_*` environment variables: secrets from Kubernetes Secrets (Vault via
External Secrets), the rest from Helm values (`opensearchConfig` in `values.yaml` / `envs/<env>`).

## State and locking

`backend "kubernetes"` stores the state in Secret `tfstate-default-opensearch-config` of
`opensearch-<env>` and locks with a Lease. The Job's ServiceAccount may only manage Secrets and
Leases of that namespace. The state contains the service users' passwords: keep the namespace's
Secret access restricted (it is, through RBAC). View it:
`kubectl -n opensearch-test get secret tfstate-default-opensearch-config -o jsonpath='{.data.tfstate}' | base64 -d | gunzip | head`.

## Provider authentication

The provider logs in as `admin` (credentials from the operator's Secret). Production improvement:
a dedicated `terraform` internal user with `security_rest_api_access` + `manage` permissions only.

## Lessons encoded in the code

- OpenSearch adds defaults to ISM actions (`retry`, rollover `copy_alias`): they are spelled out,
  otherwise `terraform plan` always shows a change.
- The first ISM policy creates the ISM system index: policies are created **sequentially**
  (`depends_on`) to avoid `resource_already_exists_exception`.
- `all_access` / `kibana_user` mappings exist by default: Terraform takes them over (create = overwrite).
  `terraform destroy` would delete them (the admin client certificate keeps super-admin access).

## Drift

The CronJob runs `terraform plan -detailed-exitcode` hourly: exit 2 (changes) fails the Job →
alert `OpenSearchConfigDrift` (+ the generic `KubeJobFailed`). Run it now:

```bash
kubectl -n opensearch-test create job drift-now --from=cronjob/test-opensearch-terraform-drift
kubectl -n opensearch-test logs -f job/drift-now
```

## Change something

Edit the `.tf` files or `opensearchConfig` values → commit → `make push`. The ConfigMap changes →
the Job's checksum annotation changes → Argo CD re-runs the PostSync Job.
Locally: `cd charts/product/opensearch-cluster/files/terraform && terraform init -backend=false && terraform validate`.
