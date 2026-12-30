# Security hardening, known exceptions, lab vs production

Docs: [Pod Security Standards](https://kubernetes.io/docs/concepts/security/pod-security-standards/) ·
[PodDisruptionBudgets](https://kubernetes.io/docs/concepts/workloads/pods/disruptions/) ·
[NetworkPolicies](https://kubernetes.io/docs/concepts/services-networking/network-policies/) ·
[ResourceQuotas](https://kubernetes.io/docs/concepts/policy/resource-quotas/)

## What is in place

| Area | Measure |
|---|---|
| Identity | One LDAP directory for humans (OpenSearch, Dashboards, Vault, Grafana, Argo CD); deny by default (carol, without group, gets nothing anywhere). Break-glass local admins kept, passwords in Vault / local file |
| Secrets | Vault HA; nothing secret in Git; one least-privilege SecretStore per namespace; audience-bound short-lived tokens; secrets never regenerated (`-cas=0`) |
| TLS | TLS 1.3 everywhere it can be enforced, ECDSA, 90-day certificates auto-renewed, hostname verification on every client ([pki.md](pki.md)) |
| Pods | non-root, no privilege escalation, `drop: [ALL]`, seccomp `RuntimeDefault`, read-only root filesystems for our own workloads. Pod Security **`restricted`** enforced on cert-manager, vault, external-secrets, ldap, seaweedfs, reloader, opensearch-operator (not yet labelled: argocd, gitea, kube-system), **`baseline`** on OpenSearch (operator init helper: root with `CHOWN` only) and `privileged` on `monitoring` (node-exporter needs host access) |
| Availability | PodDisruptionBudgets on OpenSearch node pools, Vault, LDAP, cert-manager, trust-manager, External Secrets, Traefik, log producer (not yet on Argo CD / Prometheus / Grafana) |
| GitOps | AppProjects restrict sources, namespaces and cluster-scoped kinds; self-heal reverts manual changes; drift detection for OpenSearch config |
| OpenSearch | demo users removed, `admin/admin` refused, audit log, system indices protected, `destructive_requires_name`, REST API not exposed |

## Known exceptions (lab)

| Exception | Why | Production |
|---|---|---|
| Traefik → Gitea in plain HTTP | Gitea is bootstrapped before cert-manager | Git hosted outside the cluster, or Gitea with its own TLS |
| Vault root token + unseal keys in a local file | no KMS in a laptop lab | auto-unseal (KMS/HSM), root token revoked, `generate-root` with key holders |
| Plugins downloaded at every pod start | no image build in this lab | bake plugins into an image built by CI, scanned, pinned by digest |
| `python:slim` + pip at start (producer) | same | application image built by CI |
| Shared transport certificate per environment | simplicity | one certificate per node (`perNode`) |
| Single 389-DS, single SeaweedFS pod, single Grafana | one-node lab | replicated directory, distributed object storage, Grafana with a database |
| No NetworkPolicies (removed to keep the lab simple): any pod can reach any Service, egress unrestricted | simplicity; every service still requires TLS + authentication | default-deny ingress **and** egress per namespace + explicit allows (e.g. `opensearch-<env>` ← operator 9200, Prometheus 9200, Traefik 5601; `ldap` ← consumers 3636; egress to DNS, LDAP, Vault, S3, registries via proxy) |
| No ResourceQuota / LimitRange per namespace | simplicity (single tenant) | one quota per environment namespace (CPU/memory requests, storage, PVC count) + LimitRange defaults |
| the operator applies users/roles/ISM as `admin` | how the operator works | a dedicated admin account for the operator (`adminCredentialsSecret`) |
| Alertmanager without receivers | lab | mail/chat/on-call routing |
| Everything on one node | Rancher Desktop | ≥ 3 nodes across zones; the spread constraints and PDBs are already in place |
