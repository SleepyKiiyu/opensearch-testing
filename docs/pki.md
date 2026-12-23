# PKI and TLS

cert-manager 1.22.0 + trust-manager 0.26.0. Docs: [cert-manager](https://cert-manager.io/docs/) ·
[CA issuer](https://cert-manager.io/docs/configuration/ca/) · [trust-manager](https://cert-manager.io/docs/trust/trust-manager/)

## Hierarchy

```
ClusterIssuer selfsigned
   └─ Certificate sandbox-root-ca          ECDSA P-384, 10 years, never rotated (offline-style root)
        ClusterIssuer sandbox-root
           └─ Certificate sandbox-intermediate-ca   ECDSA P-384, 3 years, renewed 6 months before
                ClusterIssuer sandbox-ca  ◄── every leaf certificate
                   └─ leaves: ECDSA P-256 (OpenSearch: PKCS#8), 90 days, renewed 30 days before, new key each time
trust-manager Bundle sandbox-ca  ─► ConfigMap "sandbox-ca" (key ca.crt = root) in EVERY namespace
```

Leaf `tls.crt` = leaf + intermediate (chain), `ca.crt` = root. Clients trust the root only.
Defaults live in [`charts/lib/templates/_certificate.tpl`](../charts/lib/templates/_certificate.tpl);
the LDAP server uses RSA 3072 (broadest client compatibility for LDAPS).

## TLS everywhere

| Hop | Encryption | Verified with |
|---|---|---|
| browser → Traefik | TLS 1.3 (X25519/P-256/P-384), HSTS | lab root (trust it in your OS) |
| Traefik → backends (Dashboards, Vault, Argo CD, Grafana, Prometheus, Alertmanager, S3) | TLS (re-encryption) | `ServersTransport` + root CA, server name checked |
| OpenSearch transport / HTTP | TLS 1.3, AES-GCM / ChaCha20 | `nodesDn` / root CA |
| Dashboards → OpenSearch | TLS 1.3 | `verificationMode: full` |
| OpenSearch → LDAP, Vault → LDAP, Grafana → LDAP, Dex → LDAP | LDAPS, TLS 1.3 | root CA + hostname |
| OpenSearch → SeaweedFS (snapshots) | HTTPS | JVM truststore (JDK CAs + root) |
| ESO → Vault, Vault ↔ Vault | TLS 1.3 | root CA |
| Prometheus → targets | TLS where the target serves it (OpenSearch, Prometheus, Alertmanager, Grafana) | root CA |
| SeaweedFS internal gRPC | mTLS (chart-internal CA) | — |
| Argo CD → Gitea | SSH (host key pinned) | known_hosts |

Known plaintext hops: Traefik → Gitea (Gitea exists before cert-manager) and metrics endpoints of
some components (kubelet-style, inside the cluster). See [security.md](security.md).

## Operations

- `kubectl get certificate -A` (READY column), alerts `CertificateNotReady` / `CertificateRenewalFailing`.
- Inspect: `kubectl -n opensearch-prod get secret prod-opensearch-http-tls -o jsonpath='{.data.tls\.crt}' | base64 -d | openssl x509 -noout -subject -issuer -dates -ext subjectAltName`.
- Reloading after renewal: see [operations.md §10](operations.md#10-certificates).
- The root CA private key is a Kubernetes Secret (`cert-manager/sandbox-root-ca`): in production the
  root stays offline and only the intermediate (or an external issuer such as Vault PKI) lives in the cluster.
