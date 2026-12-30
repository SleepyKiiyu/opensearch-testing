# opensearch-testing

A **production-grade OpenSearch / OpenSearch Dashboards** platform on Rancher Desktop, deployed
entirely with **GitOps (Argo CD)**. The surrounding components (PKI, Vault, LDAP, monitoring, S3)
exist to give OpenSearch a realistic environment and are fully configurable too.

Two independent OpenSearch environments run side by side: **test** and **prod**.

```
                                  Rancher Desktop (k3s, 1 node, 12 CPU / 40 GB)
 bootstrap (make) ─► Gitea ─► Argo CD ──┬─► platform (app of apps, ordered by sync waves)
                     (Git, SSH)         │     prometheus-crds, reloader ─► cert-manager ─► trust-manager ─► vault (HA Raft)
                                        │     ─► external-secrets ─► traefik-config ─► ldap (389-DS) ─► seaweedfs (S3)
                                        │     ─► monitoring (Prometheus/Alertmanager/Grafana/node-exporter) ─► argocd (self)
                                        └─► product
                                              opensearch-operator (3.0.0, once per cluster, upstream chart)
                                              product-test / product-prod  (groups test / prod: namespaces opensearch-<group>)
                                                 upstream opensearch-cluster chart: OpenSearchCluster + Dashboards
                                                 + users/roles/role bindings/ISM/templates (operator resources) ─► tests Job
                                                 log-producer (Python) · alerts
```

| Concern | How |
|---|---|
| OpenSearch 3.10.1 + Dashboards 3.10.0 | [opensearch-k8s-operator](https://github.com/opensearch-project/opensearch-k8s-operator) 3.0.0: the **upstream** `opensearch-operator` and `opensearch-cluster` charts of release `v3.0.0`, unmodified (values only; upgrade = bump the chart versions). One release per group (environment): every resource `<group>-opensearch-*`, label `group=<group>` |
| Users, roles, role mappings, ISM, index template, snapshot policy | **operator resources** rendered by the upstream chart from values (`opensearch.roles`, `opensearch.users`, `opensearch.usersRoleBinding`…; deprecated in operator v4, temporary); audit = `audit.yml`, cluster settings = `opensearch.yml` |
| Authentication | LDAP (389-DS, FreeIPA layout, `dc=sandbox,dc=home,dc=arpa`) for OpenSearch, Dashboards, Vault, Grafana, Argo CD |
| TLS | cert-manager: root CA (P-384) → intermediate → ECDSA P-256 leaves, 90 days; **TLS 1.3 only** everywhere |
| Secrets | HashiCorp Vault 2.2 HA (Raft, 3 pods) + External Secrets Operator (one least-privilege SecretStore per namespace) |
| Ingress | Rancher Desktop's Traefik (configured by GitOps), `https://<name>.sandbox.home.arpa:8443` |
| Monitoring | kube-prometheus-stack (Prometheus ×2, Alertmanager ×2, Grafana, node-exporter) + OpenSearch exporter plugin, 34 alert rules, dashboards |
| Snapshots | SeaweedFS (S3 API over HTTPS), Snapshot Management policy, restore drill |

## Documentation

| Topic | |
|---|---|
| **OpenSearch** (concepts, topology, security model, TLS, configuration, ISM, snapshots, sizing) | [docs/opensearch.md](docs/opensearch.md) |
| **OpenSearch Dashboards** (login, tenants, read-only mode, configuration) | [docs/opensearch-dashboards.md](docs/opensearch-dashboards.md) |
| **Operations / runbooks** (rolling restart, upgrade, scaling, incidents, restart of the lab) | [docs/operations.md](docs/operations.md) |
| Users, roles, role bindings, ISM, snapshots (operator resources) · **why no roles.yml** | [docs/opensearch-security.md](docs/opensearch-security.md) |
| LDAP: 389-DS + **FreeIPA guide for sandbox.home.arpa** | [docs/ldap.md](docs/ldap.md) |
| GitOps: Gitea, Argo CD, app of apps, sync waves | [docs/gitops.md](docs/gitops.md) |
| Vault + External Secrets | [docs/vault.md](docs/vault.md) |
| PKI and TLS | [docs/pki.md](docs/pki.md) |
| Ingress (Traefik) and private DNS | [docs/ingress.md](docs/ingress.md) |
| Monitoring and alerting | [docs/monitoring.md](docs/monitoring.md) |
| Security hardening, known exceptions, lab vs production | [docs/security.md](docs/security.md) |

## Quick start (from an empty Rancher Desktop)

Prerequisites: Rancher Desktop with Kubernetes and its bundled Traefik enabled (VM ≥ 12 CPU / 40 GB),
`kubectl`, `helm`, `git`, `curl`, `python3`, `ssh-keygen`, `openssl`.

```bash
make bootstrap        # Gitea + push this branch + Argo CD + root Application (≈5 min)
make apps             # watch the platform converge; Vault stops at "Progressing" (sealed)
make vault-init       # one time: init + unseal Vault, create the GitOps role  -> everything converges
make status           # all Applications Synced/Healthy (≈15 min for both OpenSearch clusters)
```

Daily loop: edit files → `git commit` → **`make push`** (Argo CD follows branch `production-grade`
of the in-cluster Gitea). After a Rancher Desktop restart: **`make vault-unseal`**.

Add this line to `/etc/hosts` to use the URLs from a browser (in-cluster, CoreDNS resolves them already):

```
127.0.0.1 git.sandbox.home.arpa argocd.sandbox.home.arpa vault.sandbox.home.arpa grafana.sandbox.home.arpa prometheus.sandbox.home.arpa alertmanager.sandbox.home.arpa traefik.sandbox.home.arpa s3.sandbox.home.arpa seaweedfs.sandbox.home.arpa dashboards.test.sandbox.home.arpa dashboards.prod.sandbox.home.arpa
```

Trust the lab CA in your browser/OS to avoid warnings:
`kubectl -n cert-manager get cm sandbox-ca -o jsonpath='{.data.ca\.crt}' > sandbox-root-ca.crt`.

## URLs and logins

| URL (`:8443`) | Login |
|---|---|
| https://dashboards.test.sandbox.home.arpa:8443 , https://dashboards.prod.sandbox.home.arpa:8443 | LDAP: `alice` (admin), `bob` (read-only) · break-glass `admin` |
| https://argocd.sandbox.home.arpa:8443 | SSO button (LDAP through Dex: `alice` admin, `bob` read-only) · break-glass `admin` (`make argocd-password`) |
| https://vault.sandbox.home.arpa:8443 | method LDAP (`alice` = admin policy) · root token: `make vault-root-token` (break-glass) |
| https://grafana.sandbox.home.arpa:8443 | LDAP (`alice` Admin, `bob` Viewer) · break-glass `admin` |
| https://prometheus… , https://alertmanager… , https://traefik… | basic auth `ops` |
| https://git.sandbox.home.arpa:8443 | `gitea-admin` (`~/.config/opensearch-lab/gitea-admin.json`) |
| https://s3.sandbox.home.arpa:8443 | S3 API (SigV4 keys in Vault) |

The OpenSearch REST API is **not exposed** (no ingress, by design): use `make os-api ENV=test`
(port-forward), Dashboards Dev Tools, or `make os-curl ENV=test P=/_cat/indices?v`.

Passwords live in Vault (never in Git). Read one (needs a Vault login, e.g. LDAP alice):

```bash
kubectl -n vault exec -it vault-0 -c vault -- sh -c 'vault login -method=ldap username=alice && vault kv get secret/platform/ldap/users'
```

| Vault path (KV v2 `secret/`) | Content |
|---|---|
| `platform/ldap/users` | LDAP test users `alice`, `bob`, `carol` |
| `platform/ldap/directory-manager`, `platform/ldap/bind-<consumer>` | 389-DS admin, one bind account per consumer |
| `<env>/opensearch/admin`, `<env>/opensearch/kibanaserver` | OpenSearch bootstrap users (**created once, never regenerated**) |
| `<env>/opensearch/{app-writer,monitoring,dashboards-cookie,s3-snapshots}` | service users, Dashboards cookie key, S3 keys |
| `platform/monitoring/{grafana-admin,basic-auth}`, `platform/seaweedfs/s3-admin` | platform credentials |

## Test cases (run automatically after every sync, `37/37`)

| LDAP group | User | OpenSearch roles | Verified |
|---|---|---|---|
| `opensearch-admins` | alice | `all_access`, `kibana_user` | create/delete indices, cluster settings, security API, Dashboards writes |
| `opensearch-readonly` | bob | `readonly-all` (read on `*`), `kibana_user`, `dashboards-read-only` | reads **every** index (incl. new ones, data streams); 403 on write/create/delete/settings/security; Dashboards read-only mode |
| (none) | carol | — | authenticates, 403 on everything |

See `charts/product/opensearch-cluster/files/tests/run_tests.py` and `kubectl -n opensearch-test logs job/test-opensearch-tests`.

## Repository layout

```
Makefile                         entry points (make help)
bootstrap/                       one-time install: Gitea, Argo CD values, root app, scripts (vault-init, push, os.sh...)
argocd/root|platform|product/    app-of-apps charts (Applications, AppProjects, sync waves)
charts/lib/                      library chart: TLS route, certificate, Vault SecretStore
charts/platform/<component>/     wrapper charts: cert-manager, trust-manager, vault, external-secrets, traefik-config,
                                 ldap, seaweedfs, monitoring
charts/product/opensearch-operator/   the operator: UPSTREAM chart 3.0.14 (operator 3.0.0) + values only
charts/product/opensearch-cluster/    one group: UPSTREAM chart opensearch-cluster 3.3.5 (values opensearch.*) + TLS, secrets,
                                      snapshot policy, route, tests, alerts, name validation
charts/product/log-producer/          Python application writing to the app-logs data stream
envs/test|prod/values.yaml       per-group values: group name, resource names, topology, sizes, users, retention
docs/                            documentation
```

## Versions (latest tagged releases, December 2026)

| Component | Version | Component | Version |
|---|---|---|---|
| OpenSearch / Dashboards | 3.10.1 / 3.10.0 | Argo CD | 3.6.7 (chart 10.20.13) |
| OpenSearch operator | 3.0.0 (upstream chart 3.0.14) | Vault | 2.2.2 (chart 0.35.0) |
| opensearch-cluster chart | 3.3.5 (upstream, tag v3.0.0) | External Secrets | 3.0.0 |
| Prometheus exporter plugin | 3.10.1.0 | cert-manager / trust-manager | 1.22.0 / 0.26.0 |
| upstream chart repo | opensearch-project.github.io/opensearch-k8s-operator | kube-prometheus-stack | 96.9.3 |
| 389-DS | 2.6.1 (c9s, pinned by digest) | SeaweedFS | 4.59 |
| Traefik | 3.7.15 (Rancher Desktop bundled) | Gitea | chart 12.7.0 |
| Python (producer/tests) | 3.15.3 | Reloader | 2.2.21 |
