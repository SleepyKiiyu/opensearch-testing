{{- define "root.global" -}}
global:
  git: {{ toYaml .Values.git | nindent 4 }}
  domain: {{ .Values.domain }}
  httpsPort: {{ .Values.httpsPort }}
  environments: {{ toYaml .Values.environments | nindent 4 }}
{{- end -}}

{{- define "root.syncPolicy" -}}
syncPolicy:
  automated:
    prune: true
    selfHeal: true
  retry:
    limit: 10
    backoff: {duration: 15s, factor: 2, maxDuration: 5m}
{{- end -}}
