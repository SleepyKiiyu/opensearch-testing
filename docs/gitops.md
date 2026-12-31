# GitOps — Gitea + Argo CD

Argo CD 3.6.7. Docs: [Argo CD 3.6](https://argo-cd.readthedocs.io/en/release-3.6/) ·
[app of apps](https://argo-cd.readthedocs.io/en/release-3.6/operator-manual/cluster-bootstrapping/) ·
[sync waves](https://argo-cd.readthedocs.io/en/release-3.6/user-guide/sync-waves/) ·
[health checks](https://argo-cd.readthedocs.io/en/release-3.6/operator-manual/health/) ·
[multiple sources](https://argo-cd.readthedocs.io/en/release-3.6/user-guide/multiple_sources/)

## Flow

```
you: git commit  ──make push──►  Gitea (in-cluster, repo sandbox/opensearch-testing, branch production-grade)
                                    │ SSH, read-only deploy key, host key pinned
                                    ▼
                                 Argo CD ── root (app of apps) ──► AppProjects platform/product
                                                                ├─► platform ─► one Application per component
                                                                └─► product  ─► opensearch-operator, product-test, product-prod
```

- **Bootstrap** (`make bootstrap`, idempotent): installs Gitea (Helm), creates org/repo + deploy
  key, pushes the branch, installs Argo CD (Helm), registers the repository credential (Secret, never
  in Git), applies `bootstrap/root-app.yaml`. Everything else comes from Git.
- **Gitea is not managed by Argo CD** on purpose: Argo CD must not be able to delete its own source.
- Argo CD **manages itself** afterwards (platform app `argocd`: same chart + `bootstrap/argocd/values*.yaml`).
- `make push` publishes the branch and asks Argo CD to refresh every Application.

### SHA-256 repository note

This repository uses SHA-256 object IDs; Argo CD's Git client (go-git) only supports SHA-1.
`make push` therefore publishes a **SHA-1 copy** of the branch (`git fast-export | git fast-import`
into `.work/gitea-mirror.git`): same commits, authors, dates and content, different IDs. Your local
repository and GitHub are untouched. Commit IDs shown in Argo CD are the mirror's.

## App of apps and ordering

| Chart | Renders |
|---|---|
| `argocd/root` | AppProjects + Applications `platform` (wave 0) and `product` (wave 1). Global values: Git coordinates, domain, port, **environments** |
| `argocd/platform` | one Application per entry of `components` (path = wrapper chart, `chart` = upstream chart, `multiSource` = upstream chart + values from Git) |
| `argocd/product` | `opensearch-operator` + one `product-<env>` per environment (namespace `opensearch-<env>`) |

Platform waves (lower first): `-10` prometheus-crds, reloader · `-9` cert-manager · `-8` trust-manager
· `-7` vault · `-6` external-secrets · `-5` traefik-config · `-4` ldap · `-3` seaweedfs · `-2` monitoring · `-1` argocd.

Waves only work for app-of-apps because of a **custom health check on `Application`**
(Argo CD ≥ 1.8 no longer assesses child Applications): defined in `bootstrap/argocd/values.yaml`
with three more:

| Resource | Healthy when |
|---|---|
| `argoproj.io/Application` | the child app is Healthy |
| `opensearch.org/OpenSearchCluster` | `status.phase=RUNNING` and `status.health=green` (PostSync Jobs wait for it) |
| `opensearch.org/Opensearch{Role,User,UserRoleBinding,IndexTemplate,SnapshotPolicy,…}`, `OpenSearchISMPolicy` | `status.state=CREATED` (ERROR/IGNORED = Degraded) |
| `PersistentVolumeClaim` | Bound, or Pending because of `WaitForFirstConsumer` |
| `helm.cattle.io/HelmChartConfig` | always (no status) |

Inside a chart, waves order resources too: SecretStore `-5` → certificates/ExternalSecrets `-1` →
workloads and operator resources `0` → PostSync hooks (Vault config, LDAP bootstrap, tests `1`).

## AppProjects (guard rails)

- `platform`: the Git repo + the 7 Helm repositories, any namespace, any cluster-scoped kind.
- `product`: the Git repo + the upstream OpenSearch operator Helm repository (chart dependencies); only namespaces `opensearch-operator`, `opensearch-<env>`, `argocd`;
  cluster-scoped kinds limited to Namespace, CRDs, ClusterRoles/Bindings, admission webhooks.

## Authentication / RBAC

Login through **Dex → LDAP** (`bootstrap/argocd/values-platform.yaml`): `argocd-admins` → `role:admin`,
`argocd-readonly` → `role:readonly`, anyone else → nothing (`policy.default: ""`).
Local `admin` is kept as break-glass (`make argocd-password`).
Docs: [user management](https://argo-cd.readthedocs.io/en/release-3.6/operator-manual/user-management/) ·
[Dex LDAP connector](https://dexidp.io/docs/connectors/ldap/)

## Day-to-day

| Situation | Action |
|---|---|
| change anything | edit → commit → `make push` |
| app "waiting for healthy state" with an old revision | `make resync APP=<name>` (a running sync is pinned to its revision) |
| see what an app deployed | Argo CD UI, or `kubectl -n argocd get app <name> -o yaml` |
| emergency manual change | not possible: self-heal reverts it. Change Git. |
| Helm dependencies locally | `make helm-deps` (Argo CD rebuilds them from `Chart.lock`) |
