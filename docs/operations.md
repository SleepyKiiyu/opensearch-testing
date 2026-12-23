# Operations (runbooks)

Day-2 procedures. Everything that changes the platform goes through **Git** (`git commit` +
`make push`); `kubectl` is for observing and for the few imperative actions listed here.
`ENV` is `test` or `prod`.

## 0. Tools

| Command | What |
|---|---|
| `make apps` / `make status` | Argo CD applications (sync, health) / pods not Running |
| `make os-health ENV=prod` | cluster health, nodes (roles, heap, CPU, disk), non-started shards |
| `make os-curl ENV=prod P='/_cat/indices?v'` | REST call as `admin` through a port-forward, TLS verified |
| `make os-api ENV=prod` | port-forward the REST API to `localhost:9200` (prints a curl example) |
| Dashboards → Dev Tools | REST API from the browser, with your LDAP identity |
| `kubectl -n opensearch-$ENV get events --field-selector involvedObject.name=$ENV-opensearch -w` | operator events (restarts, upgrades, scaling) |
| Grafana → Sandbox → "OpenSearch - cluster" | health, traffic, JVM, disk per node |

There is deliberately **no REST ingress**: operators use port-forward / Dev Tools, applications run in the cluster.

---

## 1. Rolling restart of OpenSearch nodes

**When**: apply a static setting by hand, recover from a stuck node, after a node-level change.

```bash
make rolling-restart ENV=prod
```

This edits `global.restartedAt` in `envs/prod/values.yaml`, commits and pushes. The value is a pod
annotation (`lab/restarted-at`, added to every pool by `templates/cluster.yaml`), so the pod template changes and the
**operator** restarts the nodes **one at a time**: it deletes a pod, waits until the node is back
and the cluster is **green** (or at least no shard is initializing/relocating and no primary would
be lost), then continues. Observed on `test`: 3 nodes restarted in ~6 minutes, cluster yellow
during each recovery, green at the end.

Prerequisites / checks:
- Every index has **≥ 1 replica** (otherwise its shards are unavailable while their node restarts).
- Before: `make os-health ENV=prod` → green, no relocating shards.
- During: `kubectl -n opensearch-prod get pods -w` and the operator events (`RollingRestart`).
- The PodDisruptionBudget (`maxUnavailable: 1`) also protects against concurrent `kubectl drain`.

Any change of `opensearch.yml` (`opensearch.settings`), JVM options, plugins or keystore triggers the
same rolling restart automatically.

Dashboards only: `make dashboards-restart ENV=prod` (Deployment rollout).

## 2. Version upgrade (OpenSearch / Dashboards)

1. Read the release notes; check the exporter plugin exists for the new version
   (`opensearch.plugins` URL in `values.yaml`) — the plugin version must match exactly.
2. Upgrade **test** first: `envs/test/values.yaml` → `opensearch.version` + `opensearch.plugins`
   (exporter URL) and `dashboards.version` → commit → `make push`. (The truststore init container
   uses the OpenSearch image: it follows automatically.)
3. The operator performs a **rolling upgrade** (one node at a time, waiting for green). Never skip
   a major version; Dashboards must not be newer than OpenSearch.
4. Wait for the test Job (`kubectl -n opensearch-test logs job/test-opensearch-tests`), then repeat for prod.

Docs: [rolling upgrade](https://docs.opensearch.org/3.10/install-and-configure/upgrade-opensearch/rolling-upgrade/)

## 3. Scaling

- **Data nodes**: change `replicas` of the pool in `envs/<env>/values.yaml`. Scale-up: new nodes join,
  shards rebalance. Scale-down: the operator drains the shards off the node first (`smartScaler`).
- **Cluster managers**: keep 3. The operator excludes a node from the voting configuration before
  removing it (no quorum loss).
- **Disk**: increase `diskSize` (the storage class must allow expansion; local-path does not → new
  pool + migrate, see §4).

## 4. Decommission / replace a node (shard allocation filtering)

```bash
OS=bootstrap/scripts/os.sh   # "os.sh curl <env> <path> [curl args...]" accepts any curl option
$OS curl prod /_cluster/settings -X PUT -d '{"persistent":{"cluster.routing.allocation.exclude._name":"prod-opensearch-data-2"}}'
$OS curl prod '/_cat/shards?h=index,shard,prirep,node' | grep data-2      # wait until empty
# ... maintenance ..., then remove the exclusion:
$OS curl prod /_cluster/settings -X PUT -d '{"persistent":{"cluster.routing.allocation.exclude._name":null}}'
```

## 5. Cluster red or yellow

1. `make os-health ENV=prod` → which shards are not STARTED.
2. Why: `make os-curl ENV=prod P='/_cluster/allocation/explain?pretty'`.
3. Typical causes: node missing (§6), disk watermark (§7), replicas > data nodes − 1,
   a shard failed to recover (`/_cluster/reroute?retry_failed=true`).
4. **Red** = data unavailable: never delete indices to "fix" it before reading the explanation.
   Restore from snapshot (§9) only if the data is really lost.

## 6. Node missing

`OpenSearchNodeMissing`: `kubectl -n opensearch-$ENV get pods`, `describe pod`, `logs -c opensearch`.
Common: OOMKilled (heap too big for the limit), PVC not attaching, plugin download failure at start
(no internet → bake plugins into an image), TLS (certificate/`nodesDn` mismatch).

Pod stuck in `Init:CrashLoopBackOff`: find the init container
(`kubectl get pod <pod> -o jsonpath='{range .status.initContainerStatuses[*]}{.name} {.lastState.terminated.reason}{"\n"}{end}'`).
Real incident in this lab: `opensearch.initHelper.resources` applies to **both** operator init containers —
`init` (chown) and `keystore` (`opensearch-keystore`, a JVM). A 64 Mi limit got `keystore`
OOMKilled during a rolling restart; the operator stopped the rollout at the first node (cluster
yellow, no data loss). Fix in Git (512 Mi), then delete the crash-looping pod so it is recreated
from the updated StatefulSet; the operator resumes the rolling restart.

## 7. Disk full / watermarks

Low (85 %): no new shards on the node · high (90 %): shards move away · flood (95 %): indices with a
shard on the node become **read-only** (`index.blocks.read_only_allow_delete`).
Fix: delete old data (shorten ISM retention), add disk or nodes. OpenSearch removes the block
automatically once the disk is below the high watermark.

## 8. Heap pressure / circuit breakers

`OpenSearchHeapHigh`, `OpenSearchCircuitBreakerTripped`: check the dashboard (GC time, heap).
Causes: too many shards, huge aggregations, fielddata on text fields. Fix the query/mapping first;
then scale up memory (heap = 50 % of the limit) or add nodes.

## 9. Snapshot and restore

- Scheduled by the SM policy `scheduled-snapshots`. Status:
  `make os-curl ENV=prod P='/_plugins/_sm/policies/scheduled-snapshots/_explain?pretty'`.
- List: `make os-curl ENV=prod P='/_cat/snapshots/snapshots?v'`.
- **Restore drill** (recommended monthly): `make restore-drill ENV=prod`.
- Restore an index: close or delete it first, then
  `POST /_snapshot/snapshots/<snapshot>/_restore {"indices":"<index>"}` (Dev Tools), or restore
  under another name with `rename_pattern` / `rename_replacement`.

## 10. Certificates

cert-manager renews every certificate 30 days before expiry (90-day certificates).
- OpenSearch: hot reload of transport/HTTP certificates (OpenSearch 3.x default) — no restart.
- LDAP, SeaweedFS: restarted automatically by **Reloader** (annotation on the workload).
- Vault, Traefik, Argo CD, Grafana, Prometheus: reload their certificates themselves.
- Dashboards: restart after renewal (`make dashboards-restart`).
- Alerts: `CertificateNotReady`, `CertificateRenewalFailing` (< 14 days left).
- Force a renewal: `kubectl -n <ns> delete secret <cert-secret>` (cert-manager reissues).

## 11. Password rotation

| What | How |
|---|---|
| LDAP user (alice…) | `vault kv patch secret/platform/ldap/users alice=<new>` → ESO (≤1 h, or annotate the ExternalSecret `force-sync=$(date +%s)`) → next `ldap` sync applies it (or `make resync APP=ldap`) |
| OpenSearch `admin` / `kibanaserver` | `vault kv patch secret/<env>/opensearch/admin password=<new>` → ESO updates the Secret → the operator writes the new hash (securityadmin Job); restart Dashboards for kibanaserver |
| `app-writer`, `monitoring` | patch in Vault → ESO → `make resync APP=product-<env>` (Terraform applies it); Reloader restarts the producer |
| LDAP bind accounts | patch `secret/platform/ldap/bind-<consumer>` → resync `ldap` + the consumer |

Vault login for humans: `kubectl -n vault exec -it vault-0 -c vault -- vault login -method=ldap username=alice`.

## 12. Vault sealed (after any Vault pod restart)

`VaultSealed` alert, ExternalSecrets in `SecretSyncedError` (running workloads keep their Secrets).

```bash
make vault-unseal     # 3 of the 5 key shares from ~/.config/opensearch-lab/vault-init.json
make vault-status
```

## 13. Restarting the whole lab (Rancher Desktop restart)

1. Start Rancher Desktop, wait for the node: `kubectl get nodes`.
2. `make vault-unseal` (Vault always starts sealed).
3. `make status`: everything converges by itself (OpenSearch clusters re-form from their volumes).
4. If an Application stays "waiting for healthy state" on an old revision: `make resync APP=<name>`.

## 14. Configuration drift

`OpenSearchConfigDrift` = the hourly `terraform plan` found a difference (someone changed a role in
Dashboards, …). Look at the failed Job's log
(`kubectl -n opensearch-$ENV logs job/<drift-job>`); either put the change in Git, or let the next
sync revert it (`make resync APP=product-$ENV`). See [terraform.md](terraform.md#drift).

## 15. Argo CD

- An Application stuck on an old revision ("waiting for healthy state of …"): `make resync APP=<app>`
  (terminates the running operation, starts a new sync on the latest commit).
- Never `kubectl edit` a managed resource: self-heal reverts it.
- Break-glass admin: `make argocd-password`.

## 16. Adding an environment

1. `argocd/root/values.yaml` → `environments: [test, prod, staging]`.
2. `envs/staging/values.yaml` (copy test).
3. SeaweedFS bucket list (`charts/platform/seaweedfs/values.yaml` → `createBuckets`); the `AppProject`
   is automatic (from `environments`).
4. Commit + `make push`: Vault creates the new secrets and roles, Argo CD creates `product-staging`.
