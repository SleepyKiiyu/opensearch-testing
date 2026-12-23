{{- /*
lib.networkPolicies - default-deny INGRESS for the namespace + explicit allows.
  dict "ctx" $ "rules" (list (dict "name" "x" "namespaces" (list "a" "b") "ports" (list 9200) "podLabels" (dict)))
Pods of the same namespace may always talk to each other. Egress is not restricted (see
docs/security.md: production would also restrict egress).
*/ -}}
{{- define "lib.networkPolicies" -}}
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: default-deny-ingress
  namespace: {{ .ctx.Release.Namespace }}
spec:
  podSelector: {}
  policyTypes: [Ingress]
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-same-namespace
  namespace: {{ .ctx.Release.Namespace }}
spec:
  podSelector: {}
  policyTypes: [Ingress]
  ingress:
    - from:
        - podSelector: {}
{{- range .rules }}
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-{{ .name }}
  namespace: {{ $.ctx.Release.Namespace }}
spec:
  podSelector:
    {{- with .podLabels }}
    matchLabels: {{ toYaml . | nindent 6 }}
    {{- else }} {}
    {{- end }}
  policyTypes: [Ingress]
  ingress:
    - from:
        - namespaceSelector:
            matchExpressions:
              - key: kubernetes.io/metadata.name
                operator: In
                values: {{ toYaml .namespaces | nindent 18 }}
      {{- with .ports }}
      ports:
        {{- range . }}
        - {protocol: TCP, port: {{ . }}}
        {{- end }}
      {{- end }}
{{- end }}
{{- end -}}
