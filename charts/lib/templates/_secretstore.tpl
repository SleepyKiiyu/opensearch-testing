{{- /*
lib.secretStore - namespaced External Secrets SecretStore "vault".
Least privilege: ESO logs in to Vault with THIS namespace's ServiceAccount "vault-auth";
the Vault role <role> is bound to that ServiceAccount + namespace and only grants its own paths.
  dict "ctx" $ "role" "ldap"
Optional: "name" (SecretStore, default "vault"), "serviceAccount" (default "vault-auth"), "labels" (dict).
The Vault role must be bound to that ServiceAccount name (charts/platform/vault/values.yaml).
*/ -}}
{{- define "lib.secretStore" -}}
apiVersion: v1
kind: ServiceAccount
metadata:
  name: {{ .serviceAccount | default "vault-auth" }}
  namespace: {{ .ctx.Release.Namespace }}
  {{- with .labels }}
  labels: {{ toYaml . | nindent 4 }}
  {{- end }}
  annotations:
    argocd.argoproj.io/sync-wave: "-5"   # before any ExternalSecret (they need the store)
automountServiceAccountToken: false
---
apiVersion: external-secrets.io/v1
kind: SecretStore
metadata:
  name: {{ .name | default "vault" }}
  namespace: {{ .ctx.Release.Namespace }}
  {{- with .labels }}
  labels: {{ toYaml . | nindent 4 }}
  {{- end }}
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
            name: {{ .serviceAccount | default "vault-auth" }}
            audiences: [vault]       # token only valid for Vault (role requires audience "vault")
{{- end -}}
