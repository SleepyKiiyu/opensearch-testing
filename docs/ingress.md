# Ingress (Traefik) and private DNS

Traefik 3.7.15 **bundled with Rancher Desktop / k3s**, configured by GitOps — not replaced.
Docs: [Traefik 3.7](https://doc.traefik.io/traefik/v3.7/) ·
[IngressRoute](https://doc.traefik.io/traefik/v3.7/reference/routing-configuration/kubernetes/crd/http/ingressroute/) ·
[TLS options](https://doc.traefik.io/traefik/v3.7/reference/routing-configuration/http/tls/tls-options/) ·
[k3s HelmChartConfig](https://docs.k3s.io/add-ons/helm) · [k3s CoreDNS customisation](https://docs.k3s.io/advanced)

## Rancher's Traefik vs your own

| | Rancher/k3s bundled (used here) | Installed by Argo CD |
|---|---|---|
| installed by | k3s Helm controller (`kube-system/traefik` HelmChart) | Argo CD |
| version | fixed by Rancher Desktop (3.7.15) | pinned in Git |
| configuration | `HelmChartConfig` merged over k3s defaults — **in Git, applied by Argo CD** | values.yaml |
| upgrades | with Rancher Desktop | when you decide |

## What `charts/platform/traefik-config` sets

- `HelmChartConfig`: HTTPS entrypoint exposed on **8443** (ports < 1024 are not allowed on this host),
  HTTP on 8080 redirecting to HTTPS, 2 replicas + PDB, JSON access logs, Prometheus ServiceMonitor,
  security-headers middleware on every HTTPS router, cross-namespace references disabled.
- `TLSOption default`: TLS 1.3 minimum, curves X25519/P-256/P-384, `sniStrict` (unknown host → no certificate).
- `Middleware security-headers`: HSTS 1 year, nosniff, `Referrer-Policy`, `X-Frame-Options: SAMEORIGIN`, `Permissions-Policy`.
- Dashboard `https://traefik.<domain>:8443` (basic auth, Vault) and the Gitea route.
- CoreDNS `coredns-custom`: `*.sandbox.home.arpa` → Traefik Service, so pods use the same URLs as browsers.

## Routes

Each component declares its route with `lib.route` ([`charts/lib/templates/_route.tpl`](../charts/lib/templates/_route.tpl)):
a cert-manager `Certificate` for the host, a `ServersTransport` (backend TLS verified with the lab
CA + expected server name) and an `IngressRoute`. Traefik CRDs are used instead of plain `Ingress`
because backend TLS verification per route needs `ServersTransport`.

| Host | Backend |
|---|---|
| `dashboards.<env>` | `<env>-opensearch-dashboards:5601` (HTTPS) |
| `argocd` / `vault` / `grafana` | argocd-server:443 / vault-active:8200 / grafana:80→3000 (HTTPS) |
| `prometheus` / `alertmanager` / `traefik` | HTTPS / HTTPS / internal, behind basic auth |
| `s3` | SeaweedFS S3 API 9443 (HTTPS) |
| `git` | gitea-http:3000 (HTTP — known exception) |
| OpenSearch REST | **none** (by design) |

## DNS

`sandbox.home.arpa` is private (RFC 8375). On the host, `/etc/hosts` maps the names to 127.0.0.1
(line in the README). Wildcard alternative: a local dnsmasq with `address=/sandbox.home.arpa/127.0.0.1`.
