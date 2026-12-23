# OpenSearch

How OpenSearch works and how it is configured in this lab. Official documentation is linked
for **OpenSearch 3.10** (the version deployed: 3.10.1).

- Configuration entry points: [`charts/product/opensearch-stack/values.yaml`](../charts/product/opensearch-stack/values.yaml)
  (shared by every environment) and [`envs/<env>/values.yaml`](../envs/) (per environment).
- **Every** `OpenSearchCluster` field with its description: [`charts/product/opensearch-cluster/values.reference.yaml`](../charts/product/opensearch-cluster/values.reference.yaml).
- Operations (rolling restart, upgrade, incidents): [operations.md](operations.md).

---

## 1. Concepts in 5 minutes

| Concept | What it is | Here |
|---|---|---|
| **Node** | One OpenSearch process (a pod). Its **roles** decide what it does. | pods `<env>-opensearch-<pool>-N` |
| **cluster_manager** role | Elected leader keeps the **cluster state** (indices, mappings, shard locations, settings). Needs a **quorum** (majority) of cluster-manager-eligible nodes: with 3, one can fail. | test: 3 mixed nodes · prod: 3 **dedicated** `masters` |
| **data** role | Holds shards, executes indexing and search. | test: 3 mixed · prod: 3 `data` |
| **ingest** role | Runs ingest pipelines before indexing. | on data nodes |
| **Index / shard / replica** | An index is split into **primary shards**; each has **replicas** on *other* nodes. A replica gives redundancy and search capacity. | `app-logs`: 1 primary + 1 replica per backing index |
| **Cluster health** | green = all shards assigned · yellow = some replicas unassigned (no redundancy) · red = some primaries unassigned (data unavailable) | alerts `OpenSearchClusterYellow/Red` |
| **Data stream** | Append-only time series made of hidden **backing indices** (`.ds-app-logs-000001`…); writes go to the newest, rollover creates the next. | `app-logs` |
| **ISM** | Index State Management: policy = states + actions + transitions (rollover, delete…). | policies `app-logs`, `security-auditlog` |
| **Security plugin** | TLS, authentication, authorization (roles), audit log, multi-tenancy. | LDAP + internal users |

Reading: [Intro](https://docs.opensearch.org/3.10/getting-started/intro/) ·
[Cluster formation and node roles](https://docs.opensearch.org/3.10/tuning-your-cluster/index/) ·
[Important settings](https://docs.opensearch.org/3.10/install-and-configure/install-opensearch/index/)

---

## 2. Who manages what

```
OpenSearchCluster (CRD) ── opensearch-k8s-operator 3.0.0 ──► StatefulSets, Services, bootstrap pod,
   ▲  rendered by charts/product/opensearch-cluster          securityadmin Job, Dashboards Deployment,
   │  (vendored 3.3.5 + LAB PATCHes)                         rolling restarts / upgrades / scaling
   │
charts/product/opensearch-stack ──► Certificates (cert-manager) · ExternalSecrets (Vault) · route (Traefik)
                                    Terraform Job ─► REST API: roles, mappings, users, ISM, data stream,
                                                     snapshot policy, audit config, cluster settings
                                    tests Job · ServiceMonitor · PrometheusRule · NetworkPolicies · quota
```

The operator owns the **cluster lifecycle**. Since v3 the operator's auxiliary CRDs
(`OpensearchUser`, `OpensearchRole`, `OpenSearchISMPolicy`, …) are deprecated (removal in v4), so
everything *inside* OpenSearch is managed by **Terraform** ([terraform.md](terraform.md)). The
deprecated `opensearch.opster.io` API group is disabled (`legacyAPI.enabled: false`).

Operator docs (tag 3.0.14): [user guide](https://github.com/opensearch-project/opensearch-k8s-operator/blob/opensearch-operator-3.0.14/docs/userguide/main.md) ·
cluster chart: [opensearch-cluster 3.3.5](https://github.com/opensearch-project/opensearch-k8s-operator/tree/opensearch-cluster-3.3.5/charts/opensearch-cluster)

### Lab patches of the vendored cluster chart (`templates/cluster.yaml`)

| Patch | Why |
|---|---|
| 1. `cluster` values are passed through `tpl` | one `values.yaml` for every environment: `"{{ .Release.Name }}-http-tls"` |
| 2. `cluster.nodePoolDefaults` merged into each node pool | PDB, spread, truststore init container, restart annotation defined once |
| 3. `cluster.security` passed through unchanged (null fields dropped) | upstream listed TLS fields one by one and missed newer CRD fields |

Regenerate the option reference after an operator upgrade:
`cd charts/product/opensearch-cluster && uv run --with pyyaml hack/gen-values-reference.py`.

---

## 3. Topology per environment

| | test | prod |
|---|---|---|
| node pools | `nodes` ×3: cluster_manager + data + ingest | `masters` ×3: cluster_manager only · `data` ×3: data + ingest |
| heap / memory limit | 1 GB / 2 GiB | masters 512 MB / 1 GiB · data 1.5 GB / 3 GiB |
| disk | 10 GiB | masters 2 GiB · data 20 GiB |
| Dashboards | 1 replica | 2 replicas (shared cookie key) |
| retention app-logs / audit | 3 d / 7 d | 30 d / 90 d |
| snapshots | every 6 h, keep 8 | every 2 h, keep 48 |

**Why dedicated cluster managers in prod?** Elections and cluster-state updates must never wait
behind a busy data node (long GC, heavy merges). Three small dedicated nodes = stable quorum.

Every node pool gets (via `nodePoolDefaults`): a **PodDisruptionBudget** (`maxUnavailable: 1`:
a node drain never takes two OpenSearch pods), **topologySpreadConstraints** (spread across
Kubernetes nodes when there are several), the truststore init container and the restart annotation.

### Sizing rules (real production)

- **Heap = 50 % of the container memory, max ~31 GB** (compressed object pointers). The other 50 % is
  the OS page cache, which Lucene relies on heavily. Here: `jvm: -Xms1g -Xmx1g` with `limits.memory: 2Gi`.
- No CPU **limit** on the JVM (CFS throttling causes latency spikes); set CPU **requests**.
- **Shard size 10–50 GB**, keep shards per node < ~25 per GB of heap. Rollover by size (`min_size`) keeps backing indices at a sane size.
- **Disk watermarks** (static here): 85 % no new shards on the node · 90 % shards move away · 95 % indices on the node become **read-only**.
- Three cluster managers (never 2, never 4): quorum = majority.

---

## 4. Security model

### 4.1 TLS (two layers)

| Layer | Port | Certificate (cert-manager, ECDSA P-256, 90 d, auto-renewed) | Policy |
|---|---|---|---|
| transport (node ↔ node) | 9300 | `<env>-opensearch-transport-tls`, CN=`<env>-opensearch-node` | TLS 1.3, AES-GCM/ChaCha20, nodes trusted through **`nodesDn`** |
| HTTP (REST) | 9200 | `<env>-opensearch-http-tls` | TLS 1.3 only (a TLS 1.2 client is refused) |
| admin client cert | — | `<env>-opensearch-admin-cert`, CN=`<env>-opensearch-admin` (**`adminDn`**) | super-admin: used by the operator's securityadmin Job only |

Keys are PKCS#8 (OpenSearch requirement). Renewed certificates are **hot-reloaded** (OpenSearch 3.x
default): no restart. The transport certificate is shared by all nodes of an environment (lab
simplification; production: one certificate per node).
Docs: [TLS](https://docs.opensearch.org/3.10/security/configuration/tls/)

### 4.2 Authentication (`config.yml`, from Vault through External Secrets)

`charts/product/opensearch-stack/templates/secrets.yaml` renders the security plugin's
`config.yml`; the operator applies it with `securityadmin`. Two **authentication domains**, tried in order:

1. `basic_internal_auth_domain` (order 0): internal users (`admin`, `kibanaserver`, `app-writer`, `monitoring`).
2. `ldap` (order 1): **LDAPS** to `ldap.ldap.svc.cluster.local:636`, TLS 1.3, CA + hostname verified,
   bind as `uid=opensearch,cn=sysaccounts,cn=etc,dc=sandbox,dc=home,dc=arpa`, users searched with `(uid={0})`.

**Authorization** (`roles_from_ldap`): the groups containing the user (`(member={0})` under
`cn=groups,cn=accounts,…`) become **backend roles** (their `cn`). Internal users are skipped
(`skip_users`): no LDAP round trip for service accounts.

Docs: [security configuration](https://docs.opensearch.org/3.10/security/configuration/configuration/) ·
[LDAP](https://docs.opensearch.org/3.10/security/authentication-backends/ldap/)

### 4.3 From backend role to permissions (Terraform)

```
LDAP group cn ──► backend role ──► roles mapping ──► role ──► permissions (cluster / index / tenant)
opensearch-admins   opensearch-admins   all_access          all_access   everything
opensearch-readonly opensearch-readonly readonly_all        readonly_all cluster_composite_ops_ro, cluster_monitor;
                                                                         index "*": read, indices_monitor, get/mappings/resolve
                                        kibana_user         Dashboards UI access
                                        dashboards_read_only marker role -> Dashboards read-only mode
```

| Role | Who | Notes |
|---|---|---|
| `all_access` | backend roles `admin`, `opensearch-admins` | includes the security REST API (`plugins.security.restapi.roles_enabled`) |
| `readonly_all` | `opensearch-readonly` | reads **every** index, including indices created later and data streams |
| `logs_writer` | user `app-writer` | `crud` + `create_index` on `app-logs*`, `.ds-app-logs*` only |
| `prometheus_exporter` | user `monitoring` | `cluster_monitor` + `indices_monitor` |

Docs: [users and roles](https://docs.opensearch.org/3.10/security/access-control/users-roles/) ·
[permissions](https://docs.opensearch.org/3.10/security/access-control/permissions/) ·
[action groups](https://docs.opensearch.org/3.10/security/access-control/default-action-groups/)

### 4.4 Bootstrap users and their passwords

| User | Password source | Hash written by |
|---|---|---|
| `admin` | Vault `secret/<env>/opensearch/admin` | the operator (from `adminCredentialsSecret`) |
| `kibanaserver` | Vault `secret/<env>/opensearch/kibanaserver` | the operator (from `opensearchCredentialsSecret`) |
| `app-writer`, `monitoring` | Vault `secret/<env>/opensearch/<user>` | Terraform |

Vault creates these secrets **only if missing** (`vault kv put -cas=0`): reinstalling OpenSearch or
the whole lab keeps the same users and passwords (as long as Vault's data is kept).
`internal_users.yml` contains only `admin` + `kibanaserver`: the image's demo users (`admin/admin`,
`kibanaro`, …) are removed (a test checks that `admin/admin` is refused).

> **Never add `roles.yml` / `roles_mapping.yml` to the security config secret.** `securityadmin`
> replaces a whole configuration type at a time: it would wipe what Terraform created.

### 4.5 Audit log

`opensearch.yml` only selects the sink (`plugins.security.audit.type: internal_opensearch` →
`security-auditlog-*` indices, deleted by ISM). *What* is audited is dynamic, managed by Terraform
(`opensearch_audit_config`): REST + transport events except AUTHENTICATED/GRANTED_PRIVILEGES,
compliance logging of security-config changes, `kibanaserver`/`monitoring` ignored.
Docs: [audit logs](https://docs.opensearch.org/3.10/security/audit-logs/index/)

---

## 5. Configuration: static vs dynamic

| Kind | Where | Effect of a change |
|---|---|---|
| **Static** (`opensearch.yml`) | `opensearch-cluster.cluster.general.additionalConfig` (all nodes) or `nodePools[].additionalConfig` | the operator **rolling-restarts** the nodes, one at a time, waiting for green |
| **Dynamic** (cluster settings API) | Terraform `opensearch_cluster_settings` | applied live, no restart |
| JVM | `nodePools[].jvm` + `config/jvm.options.d/sandbox.options` (truststore) | rolling restart |
| Keystore (secure settings) | `general.keystore` (from a Secret) | rolling restart |
| Plugins | `general.pluginsList` | rolling restart (installed at pod start, from the internet in this lab) |

Static settings used here (see `values.yaml` comments): TLS 1.3 + cipher lists, security REST API
roles, system indices protection, audit sink, `action.destructive_requires_name`, disk watermarks,
S3 client (endpoint/protocol/path style), exporter options.

Docs: [configuring OpenSearch](https://docs.opensearch.org/3.10/install-and-configure/configuring-opensearch/index/) ·
[cluster settings API](https://docs.opensearch.org/3.10/api-reference/cluster-api/cluster-settings/)

---

## 6. Data lifecycle: data stream + ISM

```
log-producer ── bulk create ──► data stream "app-logs" (template app-logs, strict mapping)
                                   └── .ds-app-logs-000001  (write index)  rollover at min_size / min_index_age
                                   └── .ds-app-logs-000002 ...             delete after retention (ISM)
```

- Template `app-logs` (`index_patterns: app-logs*`, `data_stream: {}`, 1 shard, 1 replica,
  `dynamic: strict`: unknown fields are **rejected** instead of creating mapping explosions).
- ISM policy `app-logs`: `hot` (rollover) → `delete`. For data streams the policy's
  `ism_template` matches the **stream name**; rollover needs no alias.
- Inspect: `make os-curl ENV=test P='/_plugins/_ism/explain/.ds-app-logs-*?pretty'`.

Docs: [data streams](https://docs.opensearch.org/3.10/im-plugin/data-streams/) ·
[ISM](https://docs.opensearch.org/3.10/im-plugin/ism/index/) · [ISM policies](https://docs.opensearch.org/3.10/im-plugin/ism/policies/)

---

## 7. Snapshots (backups)

- Repository `snapshots` (type `s3`) registered by the operator (`general.snapshotRepositories`):
  bucket `opensearch-<env>-snapshots` on **SeaweedFS** over HTTPS, base path `<env>-opensearch`.
- S3 keys: Vault → Secret → OpenSearch **keystore** (`s3.client.default.access_key/secret_key`).
- Trust: an init container builds a JVM truststore (JDK CAs + lab root CA), enabled by
  `config/jvm.options.d/sandbox.options`. The repository uses `s3_async_client_type: netty`:
  the default AWS CRT client has its own native TLS stack (ignores the JVM truststore) and fails.
- Schedule: Snapshot Management policy `scheduled-snapshots` (Terraform): cron + retention (`max_count`).
- **A backup only counts once restored**: `make restore-drill ENV=prod` (index → snapshot → delete → restore → compare).

Docs: [snapshot & restore](https://docs.opensearch.org/3.10/tuning-your-cluster/availability-and-recovery/snapshots/snapshot-restore/) ·
[Snapshot Management](https://docs.opensearch.org/3.10/tuning-your-cluster/availability-and-recovery/snapshots/snapshot-management/)

---

## 8. Pod security

- OpenSearch containers: non-root (uid 1000), no privilege escalation, all capabilities dropped, seccomp.
- `setVMMaxMapCount: false`: `vm.max_map_count=262144` is a **node** setting (already set on the
  Rancher Desktop VM); no privileged sysctl init container.
- The operator's `init` helper (`chown` of the data volume) runs as root with **only `CHOWN`**.
- Namespace Pod Security: `baseline` enforced, `restricted` warned.
- NetworkPolicies: default-deny ingress; allowed in: same namespace, operator (9200), Prometheus
  (9200, 8000), Traefik (5601). See [security.md](security.md).

---

## 9. Monitoring

Exporter plugin (`/_prometheus/metrics`, user `monitoring`, TLS verified) on every node →
Prometheus → alerts + Grafana dashboard "OpenSearch - cluster". See [monitoring.md](monitoring.md).
