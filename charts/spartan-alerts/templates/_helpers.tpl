{{- define "spartan-alerts.lokiRulesName" -}}
{{- printf "%s-loki-rules-%s" .root.Release.Name .name -}}
{{- end -}}

{{- define "spartan-alerts.short" -}}
{{- default (trimPrefix "service-" .Values.service.name) .Values.service.short -}}
{{- end -}}

{{- define "spartan-alerts.tokens" -}}
{{- dict "${SERVICE_NAME}" .Values.service.name "${SERVICE_SHORT}" (include "spartan-alerts.short" .) "${ENV}" .Values.env "${NAMESPACE}" .Release.Namespace "${CLUSTER_NAME}" .Values.workloadCluster "${GRAFANA_URL}" .Values.grafanaUrl "${ALERT_SLACK_SECRET}" .Values.slack.secretName "${ALERT_SLACK_CHANNEL}" .Values.slack.channel "${RUNBOOK_URL}" .Values.catalogue.runbookUrl | toJson -}}
{{- end -}}

{{- define "spartan-alerts.expandFixed" -}}
{{- $text := default "" .text | toString -}}
{{- $tokens := dict "${NAMESPACE}" .root.Release.Namespace "${SERVICE_NAME}" .root.Values.service.name "${ENV}" .root.Values.env -}}
{{- range $token := regexFindAll `\$\{[A-Z][A-Z0-9_]*\}` $text -1 | uniq -}}
{{- if not (hasKey $tokens $token) -}}{{- fail (printf "catalogue.%s: unknown token %s" $.field $token) -}}{{- end -}}
{{- $value := index $tokens $token -}}
{{- if empty $value -}}{{- fail (printf "catalogue.%s: empty token %s" $.field $token) -}}{{- end -}}
{{- $text = replace $token $value $text -}}
{{- end -}}
{{- $text -}}
{{- end -}}

{{- define "spartan-alerts.expand" -}}
{{- $text := .text | toString -}}
{{- $context := "" -}}
{{- if .field -}}{{- $context = printf "%s: " .field -}}{{- end -}}
{{- range $token := regexFindAll `\$\{[A-Z][A-Z0-9_]*\}` $text -1 | uniq -}}
{{- if not (hasKey $.tokens $token) -}}{{- fail (printf "%sunknown group token: %s" $context $token) -}}{{- end -}}
{{- $value := index $.tokens $token -}}
{{- if empty $value -}}{{- fail (printf "%sempty group token: %s" $context $token) -}}{{- end -}}
{{- $text = replace $token $value $text -}}
{{- end -}}
{{- $text -}}
{{- end -}}
