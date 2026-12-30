{{- define "spartan-alerts.lokiRulesName" -}}
{{- printf "%s-loki-rules-%s" .root.Release.Name .name -}}
{{- end -}}

{{- define "spartan-alerts.short" -}}
{{- default (trimPrefix "service-" .Values.service.name) .Values.service.short -}}
{{- end -}}

{{- define "spartan-alerts.tokens" -}}
{{- dict "${SERVICE_NAME}" .Values.service.name "${SERVICE_SHORT}" (include "spartan-alerts.short" .) "${ENV}" .Values.env "${NAMESPACE}" .Release.Namespace "${CLUSTER_NAME}" .Values.workloadCluster "${GRAFANA_URL}" .Values.grafanaUrl "${ALERT_SLACK_SECRET}" .Values.slack.secretName "${ALERT_SLACK_CHANNEL}" .Values.slack.channel "${RUNBOOK_URL}" .Values.catalogue.runbookUrl | toJson -}}
{{- end -}}

{{- define "spartan-alerts.firstCondition" -}}
{{- $strings := "\"(?:\\\\.|[^\"\\\\])*\"|'(?:\\\\.|[^'\\\\])*'|`[^`]*`" -}}
{{- $top := regexReplaceAll $strings . " " -}}
{{- range until 32 -}}
{{- $top = regexReplaceAll `\([^()\[\]{}]*\)|\[[^()\[\]{}]*\]|\{[^()\[\]{}]*\}` $top " " -}}
{{- end -}}
{{- /* A top-level or means the first condition may not be the one that fired; a comment may hold operators */ -}}
{{- if not (or (contains "#" (regexReplaceAll $strings . " ")) (regexMatch `(?i)(^|\s)or(\s|$)` $top)) -}}
{{- $and := `(?i)\s+and\s+` -}}
{{- $separators := regexFindAll $and . -1 -}}
{{- $prefix := "" -}}
{{- $found := "" -}}
{{- range $i, $part := regexSplit $and . -1 -}}
{{- if and (not $found) (lt $i (len $separators)) -}}
{{- $prefix = printf "%s%s" $prefix $part -}}
{{- $bare := regexReplaceAll $strings $prefix " " -}}
{{- if and (not (regexMatch "[\"'`]" $bare)) (eq (len (regexFindAll `\(` $bare -1)) (len (regexFindAll `\)` $bare -1))) (eq (len (regexFindAll `\{` $bare -1)) (len (regexFindAll `\}` $bare -1))) (eq (len (regexFindAll `\[` $bare -1)) (len (regexFindAll `\]` $bare -1))) -}}
{{- $found = trim $prefix -}}
{{- end -}}
{{- $prefix = printf "%s%s" $prefix (index $separators $i) -}}
{{- end -}}
{{- end -}}
{{- if le (len $found) 1000 -}}{{- $found -}}{{- end -}}
{{- end -}}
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
