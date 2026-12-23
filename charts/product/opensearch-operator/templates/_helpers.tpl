{{/* Resource names = release name ("opensearch-operator"), same as the upstream chart. */}}
{{- define "operator.name" -}}{{ .Release.Name }}{{- end -}}

{{/* Selector labels: immutable on the Deployment, kept identical to the upstream chart. */}}
{{- define "operator.selectorLabels" -}}
app.kubernetes.io/name: opensearch-operator
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{- define "operator.labels" -}}
{{ include "operator.selectorLabels" . }}
app.kubernetes.io/version: {{ .Values.image.tag | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end -}}
