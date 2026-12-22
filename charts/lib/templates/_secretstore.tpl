{{- /*
lib.secretStore - namespaced External Secrets SecretStore "vault".
Least privilege: ESO logs in to Vault with THIS namespace's ServiceAccount "vault-auth";
the Vault role <role> is bound to that ServiceAccount + namespace and only grants its own paths.
  dict "ctx" $ "role" "ldap"
*/ -}}
{{- define "lib.secretStore" -}}
apiVersion: v1
kind: ServiceAccount
metadata:
  name: vault-auth
  namespace: {{ .ctx.Release.Namespace }}
  annotations:
    argocd.argoproj.io/sync-wave: "-5"   # before any ExternalSecret (they need the store)
automountServiceAccountToken: false
---
apiVersion: external-secrets.io/v1
kind: SecretStore
metadata:
  name: vault
  namespace: {{ .ctx.Release.Namespace }}
  annotations:
    argocd.argoproj.io/sync-wave: "-5"
spec:
  provider:
    vault:
      server: https://vault.vault.svc:8200
      path: secret
      version: v2
      caProvider:
        type: ConfigMap
        name: sandbox-ca
        key: ca.crt
      auth:
        kubernetes:
          mountPath: kubernetes
          role: {{ .role }}
          serviceAccountRef:
            name: vault-auth
            audiences: [vault]       # token only valid for Vault (role requires audience "vault")
{{- end -}}
