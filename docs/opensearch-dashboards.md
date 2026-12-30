# OpenSearch Dashboards

Dashboards 3.10.0, deployed by the operator (`spec.dashboards`), configured in
[`charts/product/opensearch-cluster/values.yaml`](../charts/product/opensearch-cluster/values.yaml)
under `dashboards` (version, replicas, resources, settings); the wiring (TLS secret, CA file, cookie key,
`kibanaserver` account) is in `opensearch.cluster.dashboards` in [`values.yaml`](../charts/product/opensearch-cluster/values.yaml) + `envs/<group>/values.yaml`. URL: `https://dashboards.<env>.sandbox.home.arpa:8443`.

Docs: [Dashboards](https://docs.opensearch.org/3.10/dashboards/index/) ·
[configuration](https://docs.opensearch.org/3.10/install-and-configure/configuring-dashboards/) ·
[TLS](https://docs.opensearch.org/3.10/dashboards/install/tls/)

## How a login works

```
browser ─TLS─► Traefik ─TLS (lab CA)─► Dashboards :5601 ── basic auth of the user ─TLS (verified)─► OpenSearch :9200
                                         │ (its own connection: user "kibanaserver")
```

1. The login form sends user + password to Dashboards' security plugin (`/auth/login`).
2. Dashboards forwards them to OpenSearch: internal users first, then **LDAP**
   (see [opensearch.md §4](opensearch.md#4-security-model)). Dashboards itself never talks to LDAP.
3. Dashboards stores the session in an **encrypted cookie** (`opensearch_security.cookie.password`).
   With 2 replicas (prod) both must share the key: it comes from Vault
   (`secret/<env>/opensearch/dashboards-cookie`) through the env var `COOKIE_PASSWORD`.
4. Dashboards' own technical connection uses `kibanaserver` (`opensearchCredentialsSecret`).

To use Dashboards at all, a user needs the role `kibana_user` (mapped to both LDAP OpenSearch groups).

## Settings used (`dashboards.settings` + wiring → `opensearch_dashboards.yml`)

| Setting | Value | Why |
|---|---|---|
| `server.ssl.supportedProtocols` | `["TLSv1.3"]` | TLS 1.3 only (the operator sets the certificate from `tls.secret`) |
| `opensearch.ssl.verificationMode` | `full` | **the operator defaults to `none`**: Dashboards would trust any certificate |
| `opensearch.ssl.certificateAuthorities` | lab root CA (ConfigMap `sandbox-ca`) | to verify OpenSearch |
| `opensearch_security.cookie.secure` | `true` | cookie never sent over plain HTTP |
| `opensearch_security.cookie.password` | `${COOKIE_PASSWORD}` | shared by replicas, from Vault |
| `opensearch_security.session.ttl` / `keepalive` | 8 h / true | session lifetime extended while used |
| `opensearch_security.multitenancy.enabled` | `true` | Global + Private tenants |
| `opensearch_security.readonly_mode.roles` | `["dashboards-read-only"]` | users with this role get a read-only UI |
| `csp.strict` | `true` | Content-Security-Policy enforced |

Changing `dashboards.settings` restarts the Dashboards pods (new ConfigMap). `server.publicBaseUrl` is
a Kibana setting: Dashboards 3.x rejects it at startup.

## Tenants and read-only mode

- **Tenants** separate saved objects (index patterns, visualizations, dashboards):
  *Global* (shared), *Private* (per user). `readonly-all` grants `kibana_all_read` on the global tenant.
- **Read-only mode**: bob has the marker role `dashboards-read-only` → he can browse Discover,
  visualizations and dashboards but cannot create or edit saved objects (the tests check that
  creating an index pattern returns 403 for bob and 200 for alice).

Docs: [multi-tenancy](https://docs.opensearch.org/3.10/security/multi-tenancy/tenant-index/) ·
[multi-tenancy configuration](https://docs.opensearch.org/3.10/security/multi-tenancy/multi-tenancy-config/) ·
[read-only users](https://docs.opensearch.org/3.10/security/access-control/users-roles/)

## First steps in the UI

1. Log in as `alice` (Vault `secret/platform/ldap/users`), choose the **Global** tenant.
2. *Dashboards Management → Index patterns → Create*: `app-logs*`, time field `@timestamp`.
3. *Discover*: the log producer writes ~10 documents/s per replica (fields `level`, `service`,
   `http.status`, `http.latency_ms`, `trace_id`).
4. *Dev Tools* is the supported way to call the REST API without a REST ingress
   (alice: everything, bob: read-only requests).
5. Log in as `bob`: same data, no "Create" buttons.

## Operations

- Restart: `make dashboards-restart ENV=prod` (rolling: 2 replicas, sessions survive thanks to the shared cookie key).
- Logs: `kubectl -n opensearch-prod logs deploy/prod-opensearch-dashboards`.
- Certificate renewal: the TLS secret is mounted by the operator; renewed certificates need a
  Dashboards restart (Reloader is not wired on operator-owned Deployments: see [operations.md](operations.md#certificates)).
