{{- /*
lib.route - expose a Service through Traefik with TLS end to end:
  browser --TLS (cert-manager cert for <host>)--> Traefik --TLS (verified with the lab CA)--> backend
  dict "ctx" $ "name" "vault" "host" "vault" (short name, the domain is appended)
       "service" "vault-active" "port" 8200 "scheme" "https|http" "serverName" "vault.vault.svc"
       "middlewares" (list (dict "name" "x")) "labels" (dict)
*/ -}}
{{- define "lib.route" -}}
{{- $g := .ctx.Values.global -}}
{{- $fqdn := printf "%s.%s" .host ($g.domain | default "sandbox.home.arpa") -}}
{{- $scheme := .scheme | default "https" -}}
{{ include "lib.certificate" (dict "ctx" .ctx "name" (printf "%s-ingress" .name) "dnsNames" (list $fqdn) "labels" .labels) }}
---
{{- if eq $scheme "https" }}
apiVersion: traefik.io/v1alpha1
kind: ServersTransport
metadata:
  name: {{ .name }}-backend
  namespace: {{ .ctx.Release.Namespace }}
  {{- with .labels }}
  labels: {{ toYaml . | nindent 4 }}
  {{- end }}
spec:
  serverName: {{ .serverName }}
  rootCAs:
    - configMap: sandbox-ca          # lab CA bundle, copied into every namespace by trust-manager
---
{{- end }}
apiVersion: traefik.io/v1alpha1
kind: IngressRoute
metadata:
  name: {{ .name }}
  namespace: {{ .ctx.Release.Namespace }}
  {{- with .labels }}
  labels: {{ toYaml . | nindent 4 }}
  {{- end }}
spec:
  entryPoints: [websecure]
  routes:
    - match: Host(`{{ $fqdn }}`)
      kind: Rule
      {{- with .middlewares }}
      middlewares: {{ toYaml . | nindent 8 }}
      {{- end }}
      services:
        - name: {{ .service }}
          port: {{ .port }}
          scheme: {{ $scheme }}
          {{- if eq $scheme "https" }}
          serversTransport: {{ .name }}-backend
          {{- end }}
  tls:
    secretName: {{ .name }}-ingress-tls
{{- end -}}
