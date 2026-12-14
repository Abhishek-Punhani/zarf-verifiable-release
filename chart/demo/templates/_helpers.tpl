{{- define "demo.image" -}}
{{- if not .Values.image.digest -}}
{{- fail "image.digest is required: this chart deploys images by digest only" -}}
{{- end -}}
{{- printf "%s@%s" .Values.image.repository .Values.image.digest -}}
{{- end -}}
