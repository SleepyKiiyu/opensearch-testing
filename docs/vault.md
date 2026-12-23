# Vault + External Secrets

Vault 2.2.2 (chart 0.35.0), External Secrets Operator 3.0.0.
Docs: [seal/unseal](https://developer.hashicorp.com/vault/docs/concepts/seal) ·
[Raft storage](https://developer.hashicorp.com/vault/docs/configuration/storage/raft) ·
[Kubernetes auth](https://developer.hashicorp.com/vault/docs/auth/kubernetes) ·
[LDAP auth](https://developer.hashicorp.com/vault/docs/auth/ldap) ·
[KV v2](https://developer.hashicorp.com/vault/docs/secrets/kv/kv-v2) ·
[Helm chart](https://developer.hashicorp.com/vault/docs/platform/k8s/helm) ·
[ESO Vault provider](https://external-secrets.io/latest/provider/hashicorp-vault/) ·
[ESO templating](https://external-secrets.io/latest/guides/templating/)

## Vault

- **HA, integrated Raft storage, 3 pods** (`vault-0..2`), one leader, two followers; quorum 2/3.
- TLS 1.3 on the API (8200) and between peers (8201); certificate from cert-manager.
- **Shamir unseal**: 5 key shares, 3 needed. `make vault-init` stores shares + root token in
  `~/.config/opensearch-lab/vault-init.json` (mode 600, never in Git). Every pod restart = sealed:
  `make vault-unseal`. Production: **auto-unseal** with a cloud KMS / HSM / transit, and revoke the root token.
- Audit device → stdout (collected with the pod logs).
- Raft snapshot CronJob (daily, 7 kept, PVC `vault-snapshots`). Restore:
  `vault operator raft snapshot restore <file>` (as root/admin).

### GitOps configuration (no manual Vault configuration after init)

`make vault-init` uses the root token **once**: enable Kubernetes auth and create role `vault-gitops`
(policy: manage policies, auth, mounts, audit; create but never delete secrets). Then the PostSync Job
`vault-gitops` (`charts/platform/vault/files/configure.sh`) applies, at every sync,
[`config` in values.yaml](../charts/platform/vault/values.yaml):

| Item | Content |
|---|---|
| KV v2 at `secret/`, audit device | created if missing |
| policies | `admin`, `vault-snapshot`, one `eso-<consumer>` per namespace (`{env}` expanded for every environment) |
| Kubernetes auth roles | `<name>` = ServiceAccount `vault-auth` of namespace `<ns>`, **audience `vault`**, token TTL 1 h |
| secrets | created **only if missing** (`-cas=0`; missing fields added with `patch`): reinstalling never regenerates a password |
| LDAP auth | `ldaps://ldap…:636`, TLS 1.3, bind `uid=vault,…`; group `vault-admins` → policy `admin` |

Human login: `vault login -method=ldap username=alice` (UI: method LDAP).

## External Secrets: least privilege per namespace

No ClusterSecretStore. Each namespace that needs secrets has (from `charts/lib`, `lib.secretStore`):

```
ServiceAccount vault-auth  ──token (audience "vault", short-lived)──► Vault role <ns-role> ──► policy eso-<ns-role>
SecretStore vault (caProvider: ConfigMap sandbox-ca)                     read only secret/data/<its paths>
ExternalSecret ... ──► Kubernetes Secret
```

A compromised namespace can read only its own Vault paths (e.g. `opensearch-test` cannot read
`prod/*`). ExternalSecrets refresh hourly; force one: `kubectl annotate externalsecret <n> force-sync=$(date +%s) --overwrite`.

**Templates**: several Secrets are *rendered* from Vault values — OpenSearch `config.yml` (LDAP bind
password), the LDAP bootstrap passwords, SeaweedFS identities JSON, Grafana `ldap.toml`, basic-auth Secrets.

## Paths

See the table in the [README](../README.md#urls-and-logins). Convention: `secret/platform/<component>/…`
for shared infrastructure, `secret/<env>/opensearch/…` per environment.

## Webhook detail worth knowing

The ESO webhook shuts itself down when its certificate is not valid for `now + lookaheadInterval`.
With 90-day certificates renewed 30 days before expiry, the lookahead must be shorter than the
renewal window: `lookaheadInterval: 168h` (the default equals the whole lifetime → restart loop).
