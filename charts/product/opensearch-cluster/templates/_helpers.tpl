{{/* group (environment) name: envs/<group>/values.yaml */}}
{{- define "cluster.group" -}}{{ required "group is required (envs/<group>/values.yaml)" .Values.group }}{{- end -}}
{{/* <group>-opensearch: cluster name = Helm release name = prefix of every resource */}}
{{- define "cluster.name" -}}{{ include "cluster.group" . }}-opensearch{{- end -}}
{{/* REST API Service (upstream default: general.serviceName = cluster name) */}}
{{- define "cluster.osHost" -}}{{ include "cluster.name" . }}.{{ .Release.Namespace }}.svc{{- end -}}

{{/* Labels of every resource rendered by THIS chart (the upstream ones: opensearch.cluster.labels) */}}
{{- define "cluster.labels" -}}
group: {{ include "cluster.group" . }}
app.kubernetes.io/part-of: {{ include "cluster.name" . }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end -}}

{{/* metadata.labels block, already indented for a top-level resource */}}
{{- define "cluster.metaLabels" -}}
labels: {{- include "cluster.labels" . | nindent 2 }}
{{- end -}}

{{/* LDAP connection block for config.yml (authc + authz) */}}
{{- define "cluster.ldapConnection" -}}
{{- $l := .Values.securityConfig.ldap -}}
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

{{/* cluster.expect: fail the rendering when a literal value (envs/<group>/values.yaml) does not
     match what this chart creates. dict "what" "path.in.values" "got" $actual "want" $expected */}}
{{- define "cluster.expect" -}}
{{- if ne (toJson .got) (toJson .want) -}}
{{- fail (printf "\n%s must be %s (got %s): every name follows group=<group> -> <group>-opensearch-<name> (envs/<group>/values.yaml)" .what (toJson .want) (toJson .got)) -}}
{{- end -}}
{{- end -}}
