{{- /*
lib.certificate - cert-manager Certificate issued by the lab intermediate CA.
  dict "ctx" $ "name" "x" "secretName" "x-tls" "commonName" "" "dnsNames" (list) "ipAddresses" (list)
       "usages" (list) "encoding" "PKCS1|PKCS8" "algorithm" "ECDSA|RSA" "size" 256 "subject" (dict)
       "labels" (dict)  -> on the Certificate AND on the Secret it produces
Defaults: ECDSA P-256, 90 days, renewed 30 days before expiry, new key at every renewal.
*/ -}}
{{- define "lib.certificate" -}}
{{- $pki := .ctx.Values.global.pki | default dict -}}
apiVersion: cert-manager.io/v1
kind: Certificate
metadata:
  name: {{ .name }}
  namespace: {{ .namespace | default .ctx.Release.Namespace }}
  {{- with .labels }}
  labels: {{ toYaml . | nindent 4 }}
  {{- end }}
  {{- with .annotations }}
  annotations: {{ toYaml . | nindent 4 }}
  {{- end }}
spec:
  secretName: {{ .secretName | default (printf "%s-tls" .name) }}
  {{- with .commonName }}
  commonName: {{ . }}
  {{- end }}
  {{- with .subject }}
  subject: {{ toYaml . | nindent 4 }}
  {{- end }}
  duration: {{ .duration | default $pki.leafDuration | default "2160h" }}
  renewBefore: {{ .renewBefore | default $pki.leafRenewBefore | default "720h" }}
  privateKey:
    algorithm: {{ .algorithm | default $pki.leafAlgorithm | default "ECDSA" }}
    size: {{ .size | default $pki.leafSize | default 256 }}
    encoding: {{ .encoding | default "PKCS1" }}
    rotationPolicy: Always
  {{- with .dnsNames }}
  dnsNames: {{ toYaml . | nindent 4 }}
  {{- end }}
  {{- with .ipAddresses }}
  ipAddresses: {{ toYaml . | nindent 4 }}
  {{- end }}
  usages: {{ toYaml (.usages | default (list "server auth" "digital signature")) | nindent 4 }}
  {{- $secretTemplate := .secretTemplate | default dict }}
  {{- with .labels }}
  {{- $secretTemplate = merge (dict "labels" (merge (get $secretTemplate "labels" | default dict) .)) $secretTemplate }}
  {{- end }}
  {{- with $secretTemplate }}
  secretTemplate: {{ toYaml . | nindent 4 }}
  {{- end }}
  issuerRef:
    kind: ClusterIssuer
    name: {{ $pki.issuer | default "sandbox-ca" }}
{{- end -}}
