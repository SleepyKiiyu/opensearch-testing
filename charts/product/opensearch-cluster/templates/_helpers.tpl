{{/* <env>-opensearch: cluster name = Helm release name (set by the product Application) */}}
{{- define "cluster.name" -}}{{ .Release.Name }}{{- end -}}
{{- define "cluster.env" -}}{{ required "environment is required" .Values.environment }}{{- end -}}
{{- define "cluster.osHost" -}}{{ .Release.Name }}.{{ .Release.Namespace }}.svc{{- end -}}
{{/* LDAP connection block for config.yml (authc + authz) */}}
{{- define "cluster.ldapConnection" -}}
{{- $l := .Values.security.ldap -}}
enable_ssl: true
enable_start_tls: false
enable_ssl_client_auth: false
verify_hostnames: true
pemtrustedcas_filepath: /usr/share/opensearch/config/sandbox-ca/ca.crt
enabled_ssl_protocols: ["TLSv1.3"]
hosts:
{{- range $l.hosts }}
  - {{ . }}
{{- end }}
bind_dn: {{ $l.bindDn | quote }}
password: "{{ `{{ .bindPassword }}` }}"
userbase: {{ $l.userBase | quote }}
usersearch: {{ $l.userSearch | quote }}
username_attribute: {{ $l.usernameAttribute }}
{{- end -}}
