# LDAP — 389 Directory Server (in the lab) and FreeIPA (guide)

Domain **`sandbox.home.arpa`** → base DN **`dc=sandbox,dc=home,dc=arpa`**, Kerberos realm (FreeIPA)
**`SANDBOX.HOME.ARPA`**. `home.arpa` is reserved for private networks by
[RFC 8375](https://www.rfc-editor.org/rfc/rfc8375): it can never collide with a public domain.

The lab runs **389-DS**, the LDAP server inside FreeIPA/RHDS, with **the same tree as FreeIPA**:
moving to a real FreeIPA only changes the host name, the bind account and the CA.

## 1. Directory tree

```
dc=sandbox,dc=home,dc=arpa
├── cn=accounts
│   ├── cn=users     uid=alice  uid=bob  uid=carol             (inetOrgPerson, login attribute: uid)
│   └── cn=groups    cn=opensearch-admins   member: uid=alice,cn=users,cn=accounts,dc=sandbox,dc=home,dc=arpa
│                    cn=opensearch-readonly member: uid=bob,...
│                    cn=vault-admins cn=argocd-admins cn=argocd-readonly cn=grafana-admins cn=grafana-viewers
└── cn=etc
    └── cn=sysaccounts   uid=opensearch  uid=grafana  uid=argocd  uid=vault   (bind accounts, one per consumer)
```

| Who reads LDAP | Bind DN | Purpose |
|---|---|---|
| OpenSearch (security plugin) | `uid=opensearch,cn=sysaccounts,cn=etc,…` | authenticate users, read groups → backend roles |
| Vault (LDAP auth method) | `uid=vault,…` | human login, `vault-admins` → policy `admin` |
| Grafana | `uid=grafana,…` | `grafana-admins` → Admin, `grafana-viewers` → Viewer |
| Argo CD (Dex) | `uid=argocd,…` | `argocd-admins` → role:admin, `argocd-readonly` → role:readonly |

Groups are `groupOfNames` with **member = full user DN**; every client searches
`(&(objectClass=groupOfNames)(member=<user DN>))`.

## 2. The lab server (`charts/platform/ldap`)

- Image `quay.io/389ds/dirsrv:c9s` (389-ds-base 2.6.1) **pinned by digest** (upstream publishes no
  version tags).
- **LDAPS only** (Service port 636 → container 3636); certificate from cert-manager (lab CA),
  imported into the NSS database at startup; Reloader restarts the pod on renewal.
- TLS minimum **TLS 1.3** (`dsconf security set --tls-protocol-min TLS1.3`, applied by the bootstrap Job).
- `nsslapd-require-secure-binds: on`, anonymous access limited to the root DSE.
- ACI: system accounts can *read* identity attributes (`cn uid mail givenName sn displayName member memberOf objectClass`);
  users can change their own password. Nothing else is readable.
- Content is declared in [`values.yaml`](../charts/platform/ldap/values.yaml) (`directory.users/groups/sysaccounts`);
  passwords come from Vault (`secret/platform/ldap/*`). The **bootstrap Job** (Argo CD PostSync)
  creates the suffix, tree, entries, ACIs, and re-applies passwords and **group membership**
  (authoritative: a member removed from values is removed from LDAP) at every sync.
- Single replica (production: multi-supplier replication, ≥ 2 servers — see below).

Add a user: add it under `directory.users` and to groups in `values.yaml`, add its password field
to `platform/ldap/users` in `charts/platform/vault/values.yaml` (`config.secrets`), commit, `make push`.

### Test from a shell

```bash
kubectl -n ldap exec -it ldap-0 -- sh
export LDAPTLS_CACERT=/data/tls/ca/ca.crt
ldapwhoami -H ldaps://ldap.ldap.svc.cluster.local:636 -x -D uid=alice,cn=users,cn=accounts,dc=sandbox,dc=home,dc=arpa -W
ldapsearch -H ldaps://ldap.ldap.svc.cluster.local:636 -x -D uid=opensearch,cn=sysaccounts,cn=etc,dc=sandbox,dc=home,dc=arpa -W \
  -b cn=groups,cn=accounts,dc=sandbox,dc=home,dc=arpa '(member=uid=bob,cn=users,cn=accounts,dc=sandbox,dc=home,dc=arpa)' cn
```

What OpenSearch resolved: Dev Tools as the user → `GET _plugins/_security/authinfo`
(`backend_roles` = LDAP groups, `roles` = after the role bindings, `opensearch.usersRoleBinding`).

Docs: [389-DS documentation](https://www.port389.org/docs/389ds/documentation.html)

---

## 3. Guide: a real FreeIPA for `sandbox.home.arpa`

FreeIPA = 389-DS + MIT Kerberos + Dogtag CA + DNS + management UI/CLI. Install it on a dedicated VM
(RHEL/Rocky/AlmaLinux/Fedora), not in Kubernetes.
Docs: [FreeIPA documentation](https://www.freeipa.org/page/Documentation)

### 3.1 Server installation

```bash
# VM "ipa1.sandbox.home.arpa", static IP, forward + reverse DNS resolvable, time synchronised
hostnamectl set-hostname ipa1.sandbox.home.arpa
dnf install -y freeipa-server freeipa-server-dns
ipa-server-install \
  --domain=sandbox.home.arpa --realm=SANDBOX.HOME.ARPA \
  --hostname=ipa1.sandbox.home.arpa \
  --setup-dns --auto-forwarders --no-ntp \
  -a '<admin password>' -p '<Directory Manager password>' -U
firewall-cmd --add-service={freeipa-ldaps,freeipa-ldap,kerberos,http,https,dns} --permanent && firewall-cmd --reload
kinit admin
```

Production: add a replica (`ipa-replica-install` on `ipa2`) — LDAP clients then list both hosts.

### 3.2 Groups and users (same names as the lab)

```bash
for g in opensearch-admins opensearch-readonly vault-admins argocd-admins argocd-readonly grafana-admins grafana-viewers; do
  ipa group-add "$g"
done
ipa user-add alice --first=Alice --last=Admin --email=alice@sandbox.home.arpa --password
ipa user-add bob   --first=Bob   --last=Reader --email=bob@sandbox.home.arpa --password
ipa group-add-member opensearch-admins --users=alice
ipa group-add-member opensearch-readonly --users=bob
# ... same for vault-admins/argocd-*/grafana-*
```

> **Trap**: a password set by an administrator is **expired**: LDAP binds fail until the user sets
> their own (`kinit alice` or the web UI). Symptom: 401 in Dashboards with the right password.

### 3.3 One system account per application (bind DN)

FreeIPA system accounts live under `cn=sysaccounts,cn=etc` (no Kerberos principal, password never
expires) — exactly the lab layout:

```bash
ldapmodify -x -D "cn=Directory Manager" -W -H ldaps://ipa1.sandbox.home.arpa <<'EOF'
dn: uid=opensearch,cn=sysaccounts,cn=etc,dc=sandbox,dc=home,dc=arpa
changetype: add
objectClass: account
objectClass: simplesecurityobject
uid: opensearch
userPassword: <strong password>
passwordExpirationTime: 20380119031407Z
nsIdleTimeout: 0
EOF
```

Repeat for `vault`, `grafana`, `argocd`. Recent FreeIPA versions also offer `ipa sysaccount-add`.
FreeIPA's default ACIs let authenticated accounts read users and groups: no extra ACI needed.
Store each password in Vault: `vault kv put secret/platform/ldap/bind-opensearch dn=uid=opensearch,cn=sysaccounts,cn=etc,dc=sandbox,dc=home,dc=arpa password=…`.

### 3.4 CA certificate

FreeIPA's LDAPS certificate is signed by its own CA: `/etc/ipa/ca.crt` on any enrolled host, or
`https://ipa1.sandbox.home.arpa/ipa/config/ca.crt`. Add it to the trust bundle the clients use
(trust-manager `Bundle` sources in [`charts/platform/trust-manager/templates/bundle.yaml`](../charts/platform/trust-manager/templates/bundle.yaml):
add an `inLine` source with the FreeIPA CA) → it lands in every namespace's `sandbox-ca` ConfigMap.

### 3.5 Point the lab at FreeIPA

| File | Change |
|---|---|
| `charts/product/opensearch-cluster/values.yaml` → `security.ldap.hosts` | `[ipa1.sandbox.home.arpa:636, ipa2.sandbox.home.arpa:636]` |
| `charts/platform/vault/values.yaml` → `config.ldap.url` | `ldaps://ipa1.sandbox.home.arpa:636` |
| `charts/platform/monitoring/values.yaml` → `ldap.host` | `ipa1.sandbox.home.arpa` |
| `bootstrap/argocd/values-platform.yaml` → Dex `host` | `ipa1.sandbox.home.arpa:636` |
| `argocd/platform/values.yaml` → `components.ldap.enabled` | `false` (stop the lab 389-DS) |
| NetworkPolicies / egress | allow egress to the FreeIPA hosts if egress is restricted |

DNs, filters, group names and bind accounts stay the same.

**DNS caveat**: the lab's CoreDNS rule rewrites *every* `*.sandbox.home.arpa` name to Traefik
([ingress.md](ingress.md)), so `ipa1.sandbox.home.arpa` would resolve to Traefik inside the cluster.
With a real FreeIPA (which serves the `sandbox.home.arpa` DNS zone itself): restrict the rewrite to
the UI names (one `rewrite name exact …` per host) or move the ingress names to a sub-zone
(`*.apps.sandbox.home.arpa`), and add `forward sandbox.home.arpa <FreeIPA DNS IPs>` for the rest.
