# learning-opensearch

A small, self-contained **OpenSearch test lab on Rancher Desktop**:

| Concern | Tool | Where |
|---|---|---|
| OpenSearch 3.10.0 (3 nodes) + Dashboards, one per **environment** | [opensearch-k8s-operator](https://github.com/opensearch-project/opensearch-k8s-operator) 3.0.14, deployed with the local Helm chart `charts/opensearch-env` | `charts/opensearch-env/values.yaml` |
| Users, roles, role mappings, index template, index, ISM policy | Terraform (`opensearch-project/opensearch` provider) | `terraform/` |
| LDAP authentication + group-based authorization | OpenLDAP (`osixia/openldap:1.5.0`) | `k8s/ldap/` |
| TLS (transport, HTTP, admin client cert, Dashboards) | cert-manager v1.22 | `k8s/cert-manager/`, `charts/opensearch-env/templates/certificates.yaml` |
| Secrets | HashiCorp Vault (dev mode) + External Secrets Operator 3.0 | `k8s/vault/`, `k8s/external-secrets/`, `*/externalsecrets.yaml` |

It is deliberately as simple as possible. Everything is plain YAML, Helm and a Makefile, with no GitOps and no ingress. **It is not production-grade.** See [Lab shortcuts](#lab-shortcuts-vs-production).

> Why Terraform for security objects? The operator's auxiliary CRDs (`OpensearchUser`, `OpensearchRole`, `OpensearchUserRoleBinding`, `OpenSearchISMPolicy`, `OpensearchIndexTemplate`, …) are deprecated and will be removed in operator v4. The operator still owns the cluster, TLS wiring and the static security config (`config.yml`). Terraform manages the dynamic security objects through the REST API.

---

## Architecture

```
                      ┌──────────────── Vault (dev, ns vault) ─────────────────┐
                      │ secret/main/opensearch/{admin,dashboards,app-writer}   │
                      │ secret/ldap/{admin,bind,users}   (shared)              │
                      └───────▲────────────────────────────────────────▲───────┘
       Kubernetes auth        │                                        │  VAULT_TOKEN (port-forward :8200)
   (role external-secrets)    │                                        │
            ┌─────────────────┴───────────┐                    ┌───────┴───────────┐
            │ External Secrets Operator   │                    │ Terraform         │
            │ ClusterSecretStore "vault"  │                    │ (roles, mappings, │
            └──────┬───────────────┬──────┘                    │  users, ISM, ...) │
   K8s Secrets     │               │                           └───────┬───────────┘
   ns ldap         ▼               ▼  ns opensearch                    │ REST :9200 (port-forward, TLS)
         ┌──────────────┐   ┌──────────────────────────────────────────────────┐
         │ OpenLDAP     │◄──│ OpenSearchCluster "main-opensearch" (operator)   │
         │ dc=lab,      │389│  main-opensearch-nodes-{0,1,2}                   │
         │ dc=local     │   │  (cluster_manager, data)                         │
         │              │   │  + main-opensearch-dashboards                    │
         └──────────────┘   └───────────────▲──────────────────────────────────┘
                                            │ TLS secrets
                             cert-manager: ClusterIssuer lab-ca (self-signed "Lab Root CA")
```

Namespaces: `cert-manager`, `vault`, `external-secrets`, `ldap`, `opensearch-operator`, `opensearch`.

---

## Prerequisites

- Rancher Desktop with Kubernetes enabled (tested: RD 1.25, k3s 1.36.6, 8 CPU / 20 GB). The cluster needs about 8 GB RAM.
- `kubectl`, `helm` (shipped in `~/.rd/bin`), `terraform` ≥ 1.10 (ephemeral resources), `openssl`, `curl`, `make`.
- Every command targets the kube context **`rancher-desktop`**, whatever your current context is. Override it with `make KCTX=...`.

## Quick start

```bash
export PATH=$HOME/.rd/bin:$PATH
make up          # ~10 min on first run (image pulls)
make smoke       # 21 end-to-end checks, must print "ALL CHECKS PASSED"
```

`make up` runs, in order: `repos cert-manager vault eso vault-seed ldap operator opensearch wait tf-apply smoke`.
Every step can be re-run on its own and is idempotent. `make help` lists all targets.

### Environments (`values.yaml`)

Everything that describes the OpenSearch cluster lives in **`charts/opensearch-env/values.yaml`** (versions, node pool, resources, TLS, LDAP, Vault). Its first key is the environment name:

```yaml
environment: main      # currently the only environment
namespace: opensearch  # shared by all environments
```

`environment` prefixes **every Kubernetes resource** of the chart and **every Vault path** of that environment, so environments are fully independent:

| Item | Pattern | `main` |
|---|---|---|
| Helm release / OpenSearchCluster / `serviceName` | `<env>-opensearch` | `main-opensearch` |
| Operator-made pods / services | `<env>-opensearch-nodes-N`, `<env>-opensearch-dashboards`, `<env>-opensearch-discovery` | `main-opensearch-nodes-0` … |
| Certificates / TLS secrets | `<env>-opensearch-{transport,http,admin,dashboards}`, secrets `…-tls` / `…-admin-cert` | `main-opensearch-http-tls` … |
| Certificate DNs (`nodesDn`, `adminDn`) | `CN=<env>-opensearch-node,O=lab`, `CN=<env>-opensearch-admin,O=lab` | a node of another environment cannot join (same CA, different DN) |
| ExternalSecrets / Kubernetes secrets | `<env>-opensearch-{admin-credentials,dashboards-credentials,securityconfig}` | `main-opensearch-admin-credentials` … |
| Vault paths | `secret/<env>/opensearch/{admin,dashboards,app-writer}` | `secret/main/opensearch/admin` … |
| Terraform state | workspace `<env>` → `terraform/terraform.tfstate.d/<env>/` | workspace `main` |

**Not** prefixed: the shared infrastructure (cert-manager + `lab-ca`, Vault, ESO, the operator, OpenLDAP and its `secret/ldap/*`). Neither are the objects *inside* a cluster (roles, mappings, `app-writer`, ISM policy, index template): each environment has its own cluster, so they cannot collide.

The Makefile reads `ENV` from `values.yaml`; every environment-related target accepts an override. A second environment is just:

```bash
make vault-seed opensearch wait tf-apply smoke ENV=dev   # dev-opensearch, secret/dev/opensearch/*, workspace dev
make forward ENV=dev
make env-down ENV=dev                                    # remove that environment only
```

(Each environment needs ~7 GB RAM: 3 × 2 GiB nodes + Dashboards.)

Changing a setting: edit `values.yaml`, then `make opensearch` (= `helm upgrade --install`). The operator rolls the change out.

### Accessing the lab

There is no ingress: the URLs only work **while a port-forward is running** in a terminal.
The simplest option is one command that opens all three; each forward reconnects on its own if it drops, and Ctrl-C closes them all:

```bash
make forward
```

Or open them one at a time (one terminal each):

| What | Command | URL | Login |
|---|---|---|---|
| Dashboards | `make dashboards` | https://localhost:5601 | `alice` / `bob` (LDAP) or `admin` |
| OpenSearch REST | `make api` | https://localhost:9200 | same |
| Vault UI/API | `make vault-ui` | http://localhost:8200 | token `root` |

Getting the passwords (all of them live in Vault):

```bash
V="kubectl --context rancher-desktop -n vault exec vault-0 -- env VAULT_TOKEN=root vault"
$V kv get secret/main/opensearch/admin          # admin
$V kv get secret/ldap/users                # alice, bob
$V kv get secret/main/opensearch/app-writer     # Terraform-managed service user
```

The browser will warn about the certificate unless you trust the lab CA. Extract it with
`kubectl --context rancher-desktop -n opensearch get secret main-opensearch-http-tls -o jsonpath='{.data.ca\.crt}' | base64 -d > lab-ca.crt`
(the scripts also write it to `.work/ca.crt`).

```bash
make api &   # then:
curl --cacert .work/ca.crt -u "alice:<password>" https://localhost:9200/_plugins/_security/authinfo?pretty
```

---

## Configuration

### Repository layout

```
Makefile                         all entry points (pinned chart versions at the top)
k8s/namespaces.yaml
k8s/cert-manager/ca.yaml         self-signed root CA + ClusterIssuer lab-ca
k8s/vault/values.yaml            Vault Helm values (dev mode)
k8s/external-secrets/            ClusterSecretStore "vault"
k8s/ldap/externalsecrets.yaml    LDAP server passwords + bootstrap LDIF (rendered from Vault)
k8s/ldap/openldap.yaml           OpenLDAP Deployment + Service
charts/opensearch-env/          Helm chart = one OpenSearch environment
  values.yaml                    ALL OpenSearch settings + "environment" (prefix)
  templates/_helpers.tpl         <env>-opensearch name, labels, LDAP connection block
  templates/certificates.yaml    transport / http / admin / dashboards certificates
  templates/externalsecrets.yaml admin + dashboards credentials, security config (config.yml)
  templates/cluster.yaml         OpenSearchCluster (nodes + Dashboards)
terraform/                       security objects, ISM policy, index template, index (workspace = environment)
scripts/                         vault-seed, terraform wrapper, port-forwards, smoke tests (all environment-aware)
```

### Versions

Pinned in the `Makefile` (third-party charts) and `charts/opensearch-env/values.yaml` (`opensearch.version`, used for both OpenSearch and Dashboards, which **must** have the same version).

### OpenSearch cluster (operator)

`charts/opensearch-env/templates/cluster.yaml`, driven by `values.yaml` (examples below use `main`):

- `nodePools[nodes]`: 3 replicas, roles `cluster_manager` + `data`, 1 GB heap, 2 GiB memory, 5 GiB PVC (`local-path`).
- `security.config`:
  - `adminSecret`: cert-manager client cert `CN=main-opensearch-admin,O=lab`. The operator uses it to run `securityadmin`.
  - `adminCredentialsSecret`: `admin` username/password (from Vault). **The operator writes the bcrypt hash of this password into the `admin` user.** You never handle hashes.
  - `securityConfigSecret`: `config.yml` (authc/authz, including LDAP) + `internal_users.yml` (only `admin` and `kibanaserver`; this removes the image's demo users). The operator re-runs the `main-opensearch-securityconfig-update` job when the secret changes.
- `dashboards.opensearchCredentialsSecret`: `kibanaserver` password (from Vault). The operator sets its hash the same way.

Changing the cluster: edit `values.yaml`, then `make opensearch`. The operator does a rolling restart.

> `kubectl get opensearchcluster` resolves to the **deprecated** `opensearch.opster.io` API group. Use the full name: `kubectl get opensearchclusters.opensearch.org`.

### TLS (cert-manager)

| Certificate | Secret | Subject / SANs | Used for |
|---|---|---|---|
| `lab-root-ca` (ns cert-manager) | `lab-root-ca` | `CN=Lab Root CA` | CA behind ClusterIssuer `lab-ca` |
| `main-opensearch-transport` | `main-opensearch-transport-tls` | `CN=main-opensearch-node,O=lab`, `*.opensearch-nodes…` | node-to-node (port 9300) |
| `main-opensearch-http` | `main-opensearch-http-tls` | `main-opensearch(.opensearch.svc…)`, `*.opensearch-nodes…`, `localhost`, `127.0.0.1` | REST (9200) |
| `main-opensearch-admin` | `main-opensearch-admin-cert` | `CN=main-opensearch-admin,O=lab` | super-admin client cert |
| `main-opensearch-dashboards` | `main-opensearch-dashboards-tls` | `main-opensearch-dashboards…`, `localhost` | Dashboards HTTPS (5601) |

Requirements of the operator, and how this lab meets them:
- `tls.*.generate: false` + `secret.name`. The secrets contain `tls.crt`, `tls.key` and `ca.crt`, which cert-manager adds automatically for a CA issuer.
- Keys must be **unencrypted PKCS#8**, hence `privateKey.encoding: PKCS8`.
- One shared transport cert (`perNode: false`), so `transport.nodesDn` must match its DN: `CN=main-opensearch-node,O=lab`.
- The admin cert DN goes in `tls.http.adminDn`.

Check a certificate:
```bash
kubectl --context rancher-desktop -n opensearch get certificate
kubectl --context rancher-desktop -n opensearch get secret main-opensearch-http-tls -o jsonpath='{.data.tls\.crt}' | base64 -d | openssl x509 -noout -subject -issuer -ext subjectAltName
```

Renewal: cert-manager renews before expiry (1 year). The pods read certificates at startup, so restart them after a renewal (or enable `enableHotReload`).

### Secrets (Vault + External Secrets Operator)

**Vault runs in dev mode**: one pod, in-memory storage, auto-unsealed, root token `root`.

| Vault path (KV v2, mount `secret`) | Keys | Consumed by |
|---|---|---|
| `main/opensearch/admin` | `username`, `password` | ESO → `main-opensearch-admin-credentials`; Terraform provider login |
| `main/opensearch/dashboards` | `username`, `password` | ESO → `main-opensearch-dashboards-credentials` |
| `main/opensearch/app-writer` | `username`, `password` | Terraform → `opensearch_user.app_writer` |
| `ldap/admin` | `dn`, `password` | ESO → `openldap-env` (LDAP admin/config password) |
| `ldap/bind` | `dn`, `password` | ESO → `openldap-env` + the bind password inside `config.yml` |
| `ldap/users` | `alice`, `bob` | ESO → `openldap-bootstrap` (LDIF) |

How the pieces connect:
- `scripts/vault-seed.sh` (`make vault-seed`) writes the secrets and the `external-secrets` policy (read `secret/*`). It also enables Kubernetes auth with a role bound to the ESO service account.
- `ClusterSecretStore vault` logs in with that role. Each `ExternalSecret` refreshes every minute.
- ESO **templates** build whole files from Vault values: the LDAP bootstrap LDIF and the OpenSearch `config.yml`.
- Terraform reads the admin credentials with an **ephemeral** `vault_kv_secret_v2` resource, so they are never stored in state.

**Vault pod restart = empty Vault.** Kubernetes secrets that were already synced stay in place, so nothing breaks right away. To repopulate Vault, run:

```bash
make vault-restore     # = vault-seed + tf-apply
```

`vault-seed` reuses any value that still exists in the synced Kubernetes secrets, so admin, LDAP and Dashboards passwords stay the same. It generates only missing values: `app-writer` has no Kubernetes copy, so it gets a new password, which `tf-apply` then pushes to OpenSearch.

Rotating a password (for example bob):
```bash
V="kubectl --context rancher-desktop -n vault exec vault-0 -- env VAULT_TOKEN=root vault"
$V kv patch secret/ldap/users bob=NewPassw0rd
# ESO updates the LDIF secret within 1 min; LDAP bootstraps only on first start:
kubectl --context rancher-desktop -n ldap rollout restart deploy/openldap
```
Admin and Dashboards passwords rotate the same way (`kv patch secret/main/opensearch/admin password=...`). The operator then re-applies the security config with the new hash.

### LDAP connection

**Server**: `openldap.ldap.svc.cluster.local:389` (plain LDAP, in-cluster only), base DN `dc=lab,dc=local`.

| Entry | DN | Notes |
|---|---|---|
| Directory admin | `cn=admin,dc=lab,dc=local` | password `secret/ldap/admin` |
| **Bind (service) account** | `cn=opensearch-bind,dc=lab,dc=local` | read-only ACL; password `secret/ldap/bind` |
| Users OU | `ou=people,dc=lab,dc=local` | `inetOrgPerson`, login attribute `uid` |
| Groups OU | `ou=groups,dc=lab,dc=local` | `groupOfNames`, members by full DN |
| alice | `uid=alice,ou=people,dc=lab,dc=local` | member of `cn=os-admins` |
| bob | `uid=bob,ou=people,dc=lab,dc=local` | member of `cn=os-readers` |

The directory has **no persistence**. Every pod start bootstraps it from the LDIF in secret `openldap-bootstrap`, which ESO renders from `k8s/ldap/externalsecrets.yaml`. To add a user or group, edit that LDIF (and add a password in Vault), apply it, then `kubectl rollout restart deploy/openldap -n ldap`.

**How OpenSearch uses LDAP** (`config.yml` in `charts/opensearch-env/templates/externalsecrets.yaml`, LDAP settings under `ldap:` in `values.yaml`):

```yaml
authc:
  basic_internal_auth_domain:   # order 0: internal users (admin, kibanaserver, app-writer)
  ldap:                         # order 1: falls through to LDAP
    authentication_backend:
      type: ldap
      config:
        hosts: [openldap.ldap.svc.cluster.local:389]
        bind_dn: cn=opensearch-bind,dc=lab,dc=local
        password: <from Vault secret/ldap/bind>
        userbase: ou=people,dc=lab,dc=local
        usersearch: (uid={0})          # {0} = login name
        username_attribute: uid
authz:
  roles_from_ldap:
    authorization_backend:
      type: ldap
      config:
        rolebase: ou=groups,dc=lab,dc=local
        rolesearch: (member={0})       # {0} = user DN
        rolename: cn                   # group cn -> backend role
        userrolename: disabled
        skip_users: [admin, kibanaserver, app-writer]
```

So `alice` logs in with backend role `os-admins`, and `bob` with `os-readers`. Terraform then maps those **backend roles** to OpenSearch roles (see below).

**Testing the LDAP side:**

```bash
make ldap-search        # all entries + group members, bound as cn=opensearch-bind

# test a user's bind (password check) from inside the LDAP pod
kubectl --context rancher-desktop -n ldap exec deploy/openldap -- \
  ldapwhoami -x -H ldap://localhost -D uid=bob,ou=people,dc=lab,dc=local -w '<bob password>'

# what OpenSearch resolved for a user (backend_roles + roles)
curl --cacert .work/ca.crt -u 'bob:<password>' https://localhost:9200/_plugins/_security/authinfo?pretty
```

Troubleshooting LDAP login: check the node logs for `LDAP` / `Authentication finally failed`:
`kubectl --context rancher-desktop -n opensearch logs main-opensearch-nodes-0 | grep -i ldap`.
After changing `config.yml`, check that the `main-opensearch-securityconfig-update` job completed.

### Terraform (security objects, ISM, templates)

Run Terraform through `make tf-plan` / `make tf-apply` / `make tf-destroy`. `scripts/tf.sh` does three things: it port-forwards Vault (:8200) and OpenSearch (:9200), extracts the lab CA to `.work/ca.crt`, and sets `VAULT_TOKEN`. It also selects the **Terraform workspace named after the environment**. `terraform.workspace` drives the Vault paths (`secret/<env>/opensearch/...`), and state is local per environment: `terraform/terraform.tfstate.d/<env>/terraform.tfstate`.

| Resource | Name | What |
|---|---|---|
| `opensearch_role` | `logs_reader` | `read` on `app-logs-*`, `cluster_composite_ops_ro`, read on `global_tenant` |
| `opensearch_role` | `logs_writer` | `crud` + `create_index` on `app-logs-*` |
| `opensearch_user` | `app-writer` | internal service user, password from Vault |
| `opensearch_roles_mapping` | `all_access` | backend roles `admin`, `os-admins` |
| `opensearch_roles_mapping` | `kibana_user` | backend roles `kibanauser`, `os-admins`, `os-readers` (Dashboards access) |
| `opensearch_roles_mapping` | `logs_reader` | backend role `os-readers` |
| `opensearch_roles_mapping` | `logs_writer` | user `app-writer` |
| `opensearch_ism_policy` | `app-logs-retention` | `hot` → `delete` after 7 days, auto-attached to `app-logs-*` |
| `opensearch_composable_index_template` | `app-logs` | 1 shard / 1 replica, mappings `@timestamp`, `level`, `service`, `message` |
| `opensearch_index` | `app-logs-default` | first index (gets template + ISM policy) |

Notes:
- `all_access` and `kibana_user` mappings exist by default. Terraform overwrites them on create, and `terraform destroy` deletes them. The admin client certificate always keeps super-admin access.
- **Do not** add `roles.yml`, `roles_mapping.yml` or more users to `internal_users.yml` in the operator's security config secret. Whenever a file in that secret changes, `securityadmin` replaces that whole config type and would wipe the Terraform-managed objects of the same type. Keep a strict split: the operator owns `config.yml` and `internal_users.yml` (bootstrap users only); Terraform owns everything else.
- The ISM policy spells out the delete action's `retry` block (OpenSearch's default) to avoid a permanent diff.
- `make smoke` fails if `terraform plan` is not empty (drift check).

### Dashboards

https://localhost:5601 after `make dashboards`. Log in with an LDAP user:
- **alice**: full admin, including Security plugin UI, Index Management, Dev Tools.
- **bob**: read-only. Create an index pattern `app-logs-*` in the global tenant (alice can do that) and bob can search it in Discover.

---

## Smoke tests

`make smoke` (`scripts/smoke.sh`) checks:
- TLS chain against the lab CA, on both the REST API and Dashboards
- cluster health is green with 3 nodes
- the `admin/admin` demo password is rejected
- `kibanaserver` authenticates with its Vault password
- LDAP: alice and bob log in, wrong passwords are rejected, and the backend-role → role mappings are correct
- RBAC: app-writer can write, bob can read but not write or read cluster settings, and alice can manage indices
- the ISM policy is attached and the index template is applied
- Dashboards login as bob works through LDAP
- Terraform shows no drift

## Day-to-day

```bash
make status                 # pods, cluster, certificates, external secrets
make vault-restore          # after a Vault pod / Rancher Desktop restart
make tf-plan / tf-apply
make opensearch             # apply values.yaml changes (helm upgrade)
make env-down ENV=x         # remove one environment
make down                   # remove everything from the cluster
```

After a **Rancher Desktop restart**, the Vault dev pod restarts empty. ESO reports `SecretSyncedError` until you run `make vault-restore`. OpenSearch and LDAP keep running on the already-synced Kubernetes secrets in the meantime.

## Troubleshooting

| Symptom | Cause / fix |
|---|---|
| `opensearchclusters.opensearch.opster.io "main-opensearch" not found` | short name hits the deprecated API group. Use `opensearchclusters.opensearch.org` |
| ExternalSecret `SecretSyncedError` | Vault was restarted (dev mode) → `make vault-restore` |
| OpenLDAP crash, `failed with status 68` | the LDIF was loaded twice. Keep the `subPath` mount in `openldap.yaml` (a secret volume adds a `..data` symlink directory) |
| LDAP user gets 401 | `make ldap-search`, `ldapwhoami` (see above), then node logs. Check `main-opensearch-securityconfig` contains the right bind password |
| User authenticates but gets 403 | `authinfo` shows `backend_roles` but no `roles` → missing Terraform role mapping |
| Terraform reads `secret/default/...` | Terraform ran outside `scripts/tf.sh`, so in workspace `default`. Use `make tf-*` |
| Terraform: connection refused | run via `make tf-*` (it opens the port-forwards), not plain `terraform` |
| Vault warning "role does not have an audience" | harmless in the lab |
| Terraform warning "Deprecated Resource" on `data.vault_kv_secret_v2.app_writer` | intentional. `opensearch_user.password` cannot take an ephemeral value |

## Lab shortcuts vs production

| Lab | Production |
|---|---|
| Vault dev mode, root token `root` | HA Vault (Raft), auto-unseal, scoped auth for Terraform (AppRole/JWT), no root tokens |
| Plain LDAP (389) | LDAPS / StartTLS with `enable_ssl: true` + `pemtrustedcas_filepath`, `verify_hostnames: true` |
| LDAP without persistence | real directory (AD/FreeIPA/OpenLDAP with replication) |
| Self-signed root CA directly issuing | offline root + intermediate, trust-manager to distribute the CA |
| One shared transport cert | per-node certificates |
| Local Terraform state | remote state with locking (S3/GCS/…, Terraform Cloud) |
| port-forward access | Ingress/Gateway with TLS passthrough or re-encrypt |
| 1 GB heap, no resource tuning, no snapshots, no monitoring | sized node pools, dedicated cluster managers, snapshot repository, Prometheus exporter |

## Official documentation

- OpenSearch operator user guide: https://github.com/opensearch-project/opensearch-k8s-operator/blob/main/docs/userguide/main.md
- OpenSearch security, LDAP: https://docs.opensearch.org/latest/security/authentication-backends/ldap/
- OpenSearch security configuration (`config.yml`): https://docs.opensearch.org/latest/security/configuration/configuration/
- ISM policies: https://docs.opensearch.org/latest/im-plugin/ism/policies/
- Terraform OpenSearch provider: https://registry.terraform.io/providers/opensearch-project/opensearch/latest/docs
- Terraform Vault provider: https://registry.terraform.io/providers/hashicorp/vault/latest/docs
- cert-manager CA issuer: https://cert-manager.io/docs/configuration/ca/
- External Secrets, Vault provider: https://external-secrets.io/latest/provider/hashicorp-vault/
- Vault Kubernetes auth: https://developer.hashicorp.com/vault/docs/auth/kubernetes
- osixia/openldap image: https://github.com/osixia/docker-openldap
