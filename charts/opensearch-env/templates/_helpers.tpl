{{/* <environment>-opensearch : base name of every resource */}}
{{- define "env.name" -}}
{{- printf "%s-opensearch" (required "environment is required" .Values.environment) -}}
{{- end -}}

{{/* Vault path prefix for this environment: <environment>/opensearch */}}
{{- define "env.vaultPath" -}}
{{- printf "%s/opensearch" .Values.environment -}}
{{- end -}}

{{- define "env.labels" -}}
app.kubernetes.io/name: opensearch
app.kubernetes.io/instance: {{ include "env.name" . }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
lab/environment: {{ .Values.environment }}
{{- end -}}

{{/* LDAP connection block shared by authc and authz */}}
{{- define "env.ldapConnection" -}}
enable_ssl: {{ .Values.ldap.enableSsl }}
enable_start_tls: false
verify_hostnames: false
hosts:
{{- range .Values.ldap.hosts }}
  - {{ . }}
{{- end }}
bind_dn: {{ .Values.ldap.bindDn | quote }}
password: "{{ `{{ .bindPassword }}` }}"
userbase: {{ .Values.ldap.userBase | quote }}
usersearch: {{ .Values.ldap.userSearch | quote }}
username_attribute: {{ .Values.ldap.usernameAttribute }}
{{- end -}}
