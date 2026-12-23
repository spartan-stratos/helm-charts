{{- define "lgtm-stack.logPlainPrefix" -}}
{{- printf `^\d{4}-\d{2}-\d{2}[ T]\d{2}:\d{2}:\d{2}([,.]\d+)?(Z|[+-]\d{2}:?\d{2})?\s+\[?(%s)\]?(\s|$)` . -}}
{{- end -}}

{{- define "lgtm-stack.logKeptLevels" -}}
{{- $kept := list -}}
{{- range $level := list "trace" "debug" "info" "warn" "warning" "error" "err" "fatal" "critical" "panic" -}}
{{- $canonical := get (dict "warning" "warn" "err" "error" "critical" "fatal" "panic" "fatal") $level | default $level -}}
{{- if not (has $canonical $) -}}{{- $kept = append $kept $level -}}{{- end -}}
{{- end -}}
{{- join "|" $kept -}}
{{- end -}}

{{- define "lgtm-stack.podLogFilter" -}}
{{- $podLogs := .Values.podLogs -}}
{{- $overrides := dict -}}
{{- if hasKey $podLogs "overrides" -}}
{{- if not (kindIs "map" $podLogs.overrides) -}}{{ fail "podLogs.overrides must be an object" }}{{- end -}}
{{- $overrides = $podLogs.overrides -}}
{{- end -}}
{{- $defaultSelector := `{container=~".+"` -}}
{{- $resolved := dict -}}
{{- range $namespace, $override := $overrides -}}
{{- if or (gt (len $namespace) 63) (not (regexMatch "^[a-z0-9]([-a-z0-9]*[a-z0-9])?$" $namespace)) -}}{{ fail "podLogs override requires a valid Kubernetes namespace" }}{{- end -}}
{{- if not (kindIs "map" $override) -}}{{ fail "podLogs namespace override must be an object" }}{{- end -}}
{{- range $key, $_ := $override -}}
{{- if not (has $key (list "dropLevels" "keepPatterns" "allowDropErrorLevels")) -}}{{ fail (printf "unsupported podLogs override key: %s" $key) }}{{- end -}}
{{- end -}}
{{- $settings := dict -}}
{{- range $key := list "dropLevels" "keepPatterns" "allowDropErrorLevels" -}}
{{- $_ := set $settings $key (get $podLogs $key) -}}
{{- if hasKey $override $key -}}{{- $_ := set $settings $key (get $override $key) -}}{{- end -}}
{{- end -}}
{{- $_ := set $resolved $namespace $settings -}}
{{- $defaultSelector = printf "%s,namespace!=%s" $defaultSelector ($namespace | toJson) -}}
{{- end -}}
{{- include "lgtm-stack.podLogFilter.settings" (dict "settings" $podLogs "selector" (printf "%s}" $defaultSelector)) -}}
{{- range $namespace, $settings := $resolved -}}
{{- include "lgtm-stack.podLogFilter.settings" (dict "settings" $settings "selector" (printf `{container=~".+",namespace=%s}` ($namespace | toJson))) -}}
{{- end -}}
{{- end -}}

{{- define "lgtm-stack.podLogFilter.settings" -}}
{{- $selectorLabels := .selector -}}
{{- $root := . -}}
{{- with .settings -}}
{{- $settings := dict "logDropLevels" .dropLevels "logKeepPatterns" .keepPatterns "allowDropErrorLevels" .allowDropErrorLevels -}}
{{- include "lgtm-stack.gateway.kubernetes.validateLogDrop" $settings -}}
{{- $levels := list -}}
{{- range .dropLevels -}}{{- $levels = append $levels (lower .) -}}{{- end -}}
{{- if $levels -}}
{{- $selected := join "|" $levels -}}
{{- $jsonPresent := `(?i)"level"\s*:\s*"[^"]*"` -}}
{{- $logfmtPresent := `(?i)(^|\s)level=\S+` -}}
{{- $selectors := list (printf `%s |~ %s` $selectorLabels ((printf `(?i)"level"\s*:\s*"(%s)"` $selected) | toJson)) (printf `%s !~ %s |~ %s` $selectorLabels ($jsonPresent | toJson) ((printf `(?i)((^|\s)level=(%s)(\s|$)|%s)` $selected (include "lgtm-stack.logPlainPrefix" $selected)) | toJson)) -}}
{{- $prefixes := "" -}}
{{- range $level, $prefix := dict "info" "I" "warn" "W" "error" "E" "fatal" "F" -}}
{{- if has $level $levels -}}{{- $prefixes = printf "%s%s" $prefixes $prefix -}}{{- end -}}
{{- end -}}
{{- if $prefixes -}}
{{- $selectors = append $selectors (printf `%s !~ %s !~ %s |~ %s` $selectorLabels ($jsonPresent | toJson) ($logfmtPresent | toJson) ((printf `^[%s]\d{4} ` $prefixes) | toJson)) -}}
{{- end -}}
{{- range $selectors -}}
{{- $selector := . -}}
{{- $kept := include "lgtm-stack.logKeptLevels" $levels -}}
{{- if $kept -}}
{{- $selector = printf `%s !~ %s` $selector ((printf `(?i)("level"\s*:\s*"(%s)"|(^|\s)level="?(%s)"?(\s|$)|%s)` $kept $kept (include "lgtm-stack.logPlainPrefix" $kept)) | toJson) -}}
{{- end -}}
{{- range $root.settings.keepPatterns -}}{{- $selector = printf "%s !~ %s" $selector (. | toJson) -}}{{- end }}
        stage.match {
          selector = {{ $selector | quote }}
          action = "drop"
        }
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
