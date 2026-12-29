{{/* A list of {ns, pods, ports} as rules; .key is `from` or `to`. */}}
{{- define "namespaces.rules" -}}
{{- $key := .key -}}
{{- range .peers }}
-
  {{- if or .ns .pods }}
  {{ $key }}:
    -
      {{- if eq (.ns | default "") "*" }}
      namespaceSelector: {}
      {{- else if .ns }}
      namespaceSelector:
        matchLabels: {kubernetes.io/metadata.name: {{ .ns }}}
      {{- end }}
      {{- if or .pods (not .ns) }}
      podSelector:
        matchLabels: {{- toYaml .pods | nindent 10 }}
      {{- end }}
  {{- end }}
  {{- with .ports }}
  ports:
    {{- range . }}
    {{- $port := splitList "/" (toString .) }}
    - {port: {{ first $port }}, protocol: {{ if gt (len $port) 1 }}{{ last $port }}{{ else }}TCP{{ end }}}
    {{- end }}
  {{- end }}
{{- end }}
{{- end -}}
