# Configuration inside OpenSearch: users, roles, role bindings, ISM, snapshots

Users, roles, role mappings, ISM policies, the index template and the snapshot policy are
**operator resources** rendered by the upstream `opensearch-cluster` chart (unmodified) from the
values `opensearch.*` (`charts/product/opensearch-cluster/values.yaml` + `envs/<group>/values.yaml`).
The operator applies them through the OpenSearch REST API (as `admin`) and checks them again
every 30 seconds.

> **Temporary.** These auxiliary CRDs are deprecated by the operator and **removed in v4**
> (upstream: `docs/userguide/deprecated-crds-migration.md`). Before upgrading to v4, move this
> configuration to its replacement (security config files and/or another tool).

| Values | Kind (operator resource) | Here |
|---|---|---|
| `opensearch.roles` | `OpensearchRole` | `readonly-all`, `dashboards-read-only`, `logs-writer`, `prometheus-exporter` |
| `opensearch.users` (per group: secret names) | `OpensearchUser` | `app-writer`, `monitoring` (passwords: Vault `secret/<group>/opensearch/<user>`) |
| `opensearch.usersRoleBinding` | `OpensearchUserRoleBinding` (= role mapping) | LDAP groups `opensearch-admins`, `opensearch-readonly`; users `app-writer`, `monitoring` |
| `opensearch.indexTemplates` | `OpensearchIndexTemplate` | `app-logs` (data stream template) |
| `opensearch.ismPolicies` (per group: retention) | `OpenSearchISMPolicy` | `app-logs`, `security-auditlog` |
| `opensearch.snapshotPolicies` (per group) | `OpensearchSnapshotPolicy` (template of THIS chart: none upstream) | `scheduled-snapshots` |
| `securityConfig.audit` | `audit.yml` in the security config Secret (securityadmin) | what is audited |
| `opensearch.cluster.general.additionalConfig` | `opensearch.yml` (static) | cluster settings (`cluster.max_shards_per_node`…) |

Field reference: `kubectl explain opensearchrole.spec` (same for `opensearchuser`,
`opensearchuserrolebinding`, `opensearchismpolicy`, `opensearchindextemplate`, `opensearchsnapshotpolicy`).

## Names

The operator uses the **object name** as the name inside OpenSearch (role, user, policy, template),
so these objects are not prefixed with the group: the same `readonly-all` role exists in every
group, in the group's namespace, with the label `group=<group>`. Kubernetes names cannot contain
`_`: roles are `readonly-all`, `dashboards-read-only`… (Dashboards' read-only mode references
`dashboards-read-only` in `opensearch.cluster.dashboards.additionalConfig`).

The upstream templates render `description` unquoted (ISM policies): no `": "` inside.

## Do I need `roles.yml` / `roles_mapping.yml`? No, and never add them

There are two independent ways to put security objects into OpenSearch:

| | Security config Secret (`<group>-opensearch-securityconfig`) | Operator resources (`OpensearchRole`…) |
|---|---|---|
| applied by | the operator's securityadmin Job, **one file at a time** (`securityadmin -f <file> -t <type>`) | the operator, through the REST API |
| when | when the Secret's content changes (and at cluster creation) | continuously (every 30 s) |
| semantics | each file **replaces its whole type** in the security index | create / update one object; role bindings **add** their users and backend roles to the existing mapping |

Here the Secret holds only `config.yml` (authentication/authorization: LDAP), `internal_users.yml`
(`admin`, `kibanaserver`) and `audit.yml`. Adding `roles.yml` or `roles_mapping.yml` would make
securityadmin replace every role / mapping, wiping the ones created from the operator resources
(until the operator re-creates them, and fighting with them forever after). Built-in roles
(`all_access`, `kibana_user`…) and the image's default mappings (`all_access` ← backend role
`admin`, `kibana_server` ← `kibanaserver`) need no file either.

Known side effect of `internal_users.yml`: when the Secret changes, securityadmin replaces **all**
internal users, so `app-writer` and `monitoring` disappear for up to ~30 s until the operator
re-creates them (the log producer retries; Prometheus misses a scrape).

## Ordering and health

- ExternalSecrets (passwords) are in sync wave `-1`; the cluster and the operator resources in
  wave `0`. The operator waits for the cluster (it re-queues every 10 s while it is not ready).
- **When a group is created**, the operator's validating webhook rejects every user/role/ISM…
  resource whose `OpenSearchCluster` does not exist YET ("referenced OpenSearch cluster '…' not
  found: no matches for kind OpenSearchCluster in version opensearch.opster.io/v1" - the legacy
  API fallback hides the real "not found"). They are in the same wave as the cluster, and the
  upstream templates give them the same annotations as the cluster (no separate wave possible
  without editing them), so the first sync attempt fails for them and **Argo CD's retry applies
  them** a few seconds later (observed: everything `CREATED` within minutes of the cluster
  turning green). Only the very first sync of a group is affected.
- Argo CD health of every operator resource = its `status.state`: `CREATED` → Healthy,
  `ERROR` / `IGNORED` → Degraded (`bootstrap/argocd/values.yaml`). So the sync - and the PostSync
  tests - wait until the configuration exists inside OpenSearch.
- The `app-logs` data stream has no operator resource: the log producer's first write creates it
  (`logs-writer` grants `indices:admin/auto_create` + `indices:admin/data_stream/create` on
  `app-logs*` only). The tests wait for it.

## Drift

The operator re-applies its resources every 30 s, so a change made by hand to a managed role,
user, mapping or policy is reverted. An object that is NOT in Git (created in Dashboards or with
the API) is not touched. Status of everything:

```bash
kubectl -n opensearch-test get opensearchroles,opensearchusers,opensearchuserrolebindings,opensearchismpolicies,opensearchindextemplates,opensearchsnapshotpolicies
kubectl -n opensearch-test describe opensearchuser app-writer      # status.reason when ERROR
```

## Changing something

| Change | How |
|---|---|
| a role / binding / template (every group) | `charts/product/opensearch-cluster/values.yaml` → commit → `make push` |
| retention, rollover, snapshot schedule, users (one group) | `envs/<group>/values.yaml` → commit → `make push` |
| a service user's password | patch it in Vault → External Secrets refreshes the Secret (≤ 1 h) → the operator updates the user; Reloader restarts the log producer |
| remove an object | remove it from the values: Argo CD deletes the resource, the operator deletes it in OpenSearch |
