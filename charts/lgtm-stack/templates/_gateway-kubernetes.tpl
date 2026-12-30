{{- define "lgtm-stack.gateway.kubernetes.events" -}}
loki.source.kubernetes_events "events_{{ .index }}" {
  namespaces = {{ .namespaces | toJson }}
  log_format = "json"
  forward_to = [loki.process.events_{{ .index }}.receiver]
}
loki.process "events_{{ .index }}" {
  stage.json {
    expressions = { event_type = "type", reason = "reason", kind = "kind", event_name = "name" }
  }
  stage.drop {
    source = "event_type"
    value = "Normal"
  }
  stage.drop {
    older_than = "30m"
  }
  stage.template {
    source = "pod"
    template = {{ `{{ if eq .kind "Pod" }}{{ .event_name }}{{ end }}` | quote }}
  }
  stage.template {
    source = "k8s_namespace_name"
    template = {{ `{{ .namespace }}` | quote }}
  }
  stage.static_labels {
    values = {
      service_name = "kubernetes-events",
{{- if .lane.logEnvironment }}
      deployment_environment_name = {{ .lane.logEnvironment | quote }},
{{- end }}
    }
  }
  stage.structured_metadata {
    values = { k8s_namespace_name = "", reason = "", kind = "", pod = "" }
  }
  stage.label_drop {
    values = ["job", "instance"]
  }
  forward_to = [loki.write.events_{{ .index }}.receiver]
}
loki.write "events_{{ .index }}" {
  endpoint {
    url = "http://loki.monitoring.svc.cluster.local:3100/loki/api/v1/push"
    tenant_id = {{ .lane.id | quote }}
  }
}
{{- end -}}

{{/* Application-mode namespace checks. Scope: root, original tenant and receiver. */}}
{{- define "lgtm-stack.gateway.kubernetes.validateNamespaces" -}}
{{- $tenant := .tenant -}}
{{- $receiver := .receiver -}}
{{- if empty $receiver.namespaces }}{{ fail "receiver namespaces must be non-empty" }}{{ end }}
{{- range $receiver.namespaces }}
{{- if not (has . ($tenant.namespaces | default list)) }}{{ fail "receiver namespaces must be a subset of tenant namespaces" }}{{ end }}
{{- end }}
{{- end -}}

{{/* Complete Kubernetes pipeline. Scope: root, lane and index. */}}
{{- define "lgtm-stack.gateway.kubernetes.pipeline" -}}
{{- $root := .root -}}
{{- $tenant := .lane -}}
{{- $index := .index -}}
{{ include "lgtm-stack.gateway.receiverPrefix" (dict "index" $index "lane" $tenant "isolation" $root.Values.tenantIsolation.enabled "filterInput" (printf "otelcol.processor.filter.tenant_%d.input" $index)) | indent 6 }}
{{ include "lgtm-stack.gateway.kubernetes.filter" (dict "index" $index "lane" $tenant "isolation" $root.Values.tenantIsolation.enabled "attributesInput" (printf "otelcol.processor.attributes.tenant_%d.input" $index)) | indent 6 }}
      otelcol.processor.attributes "tenant_{{ $index }}" {
        action {
          key = "tenant"
          value = {{ $tenant.id | quote }}
          action = "upsert"
        }
        output {
{{- if $root.Values.tenantIsolation.enabled }}
          logs = [otelcol.processor.transform.tenant_{{ $index }}.input]
{{- end }}
          metrics = [otelcol.processor.transform.tenant_{{ $index }}.input]
{{- if $root.Values.tenantIsolation.enabled }}
          traces = [otelcol.processor.transform.tenant_{{ $index }}.input]
{{- end }}
        }
      }
      {{/* Prometheus promotes resource attributes, so stamp the resource too. */}}
      otelcol.processor.transform "tenant_{{ $index }}" {
{{ include "lgtm-stack.gateway.kubernetes.normalization" (dict "lane" $tenant "isolation" $root.Values.tenantIsolation.enabled) | trimPrefix "\n" | indent 8 }}
        output {
{{- if $root.Values.tenantIsolation.enabled }}
          logs = [otelcol.exporter.otlphttp.loki_{{ $index }}.input]
{{- end }}
          metrics = [otelcol.exporter.otlphttp.prometheus_{{ $index }}.input]
{{- if $root.Values.tenantIsolation.enabled }}
          traces = [otelcol.exporter.otlp.tempo_{{ $index }}.input]
{{- end }}
        }
      }
{{- if $root.Values.tenantIsolation.enabled }}
{{ include "lgtm-stack.gateway.lokiTransport" (dict "index" $index "tenantId" $tenant.id) | indent 6 }}
{{- end }}
      otelcol.exporter.otlphttp "prometheus_{{ $index }}" {
        client {
          endpoint = "http://kube-prometheus-stack-prometheus.monitoring.svc.cluster.local:9090/api/v1/otlp"
          headers = { "X-Scope-OrgID" = {{ $tenant.id | quote }} }
        }
      }
{{- if $root.Values.tenantIsolation.enabled }}
{{ include "lgtm-stack.gateway.tempoTransport" (dict "index" $index "tenantId" $tenant.id) | indent 6 }}
{{- end }}
{{- end -}}

{{/* Profile receiver validation. Scope: root and receiver. */}}
{{- define "lgtm-stack.gateway.kubernetes.validateReceiver" -}}
{{- $root := .root -}}
{{- $receiver := .receiver -}}
{{- if or (hasKey $receiver "ecs") (hasKey $receiver "environment") -}}{{ fail "Kubernetes receivers must not set ecs or environment" }}{{- end -}}
{{- end -}}

{{/* Kubernetes admission only. Scope: index, lane, isolation and attributesInput. */}}
{{- define "lgtm-stack.gateway.kubernetes.filter" -}}
{{- $lane := .lane -}}
{{- $traceInput := .attributesInput -}}
{{- if and .isolation $lane.traceDropRootDbSpans -}}
{{- $traceInput = printf "otelcol.processor.filter.trace_drop_%d.input" .index -}}
{{- end -}}
{{/* A credential may only write its own namespaces: drop any telemetry naming another namespace, in the resource or in the datapoint, log or span attributes, so one tenant cannot forge series that another tenant's or the platform's rules select by namespace. */}}
otelcol.processor.filter "tenant_{{ .index }}" {
  error_mode = "ignore"
  metrics {
    datapoint = [{{ printf "resource.attributes[\"k8s.namespace.name\"] != nil and not IsMatch(resource.attributes[\"k8s.namespace.name\"], \"^(%s)$\")" (join "|" $lane.namespaces) | quote }}, {{ printf "attributes[\"namespace\"] != nil and not IsMatch(attributes[\"namespace\"], \"^(%s)$\")" (join "|" $lane.namespaces) | quote }}]
  }
{{- if .isolation }}
  logs {
    log_record = ["resource.attributes[\"k8s.namespace.name\"] == nil", {{ printf "resource.attributes[\"k8s.namespace.name\"] != nil and not IsMatch(resource.attributes[\"k8s.namespace.name\"], \"^(%s)$\")" (join "|" $lane.namespaces) | quote }}, {{ printf "attributes[\"namespace\"] != nil and not IsMatch(attributes[\"namespace\"], \"^(%s)$\")" (join "|" $lane.namespaces) | quote }}]
  }
  traces {
    span = ["resource.attributes[\"k8s.namespace.name\"] == nil", {{ printf "resource.attributes[\"k8s.namespace.name\"] != nil and not IsMatch(resource.attributes[\"k8s.namespace.name\"], \"^(%s)$\")" (join "|" $lane.namespaces) | quote }}, {{ printf "attributes[\"namespace\"] != nil and not IsMatch(attributes[\"namespace\"], \"^(%s)$\")" (join "|" $lane.namespaces) | quote }}]
  }
{{- end }}
  output {
{{- if .isolation }}
{{- if $lane.logDropLevels }}
    logs = [otelcol.processor.filter.log_drop_{{ .index }}.input]
{{- else }}
    logs = [{{ .attributesInput }}]
{{- end }}
{{- end }}
    metrics = [{{ .attributesInput }}]
{{- if .isolation }}
    traces = [{{ $traceInput }}]
{{- end }}
  }
}
{{- if and .isolation $lane.logDropLevels }}
otelcol.processor.filter "log_drop_{{ .index }}" {
  error_mode = "ignore"
  logs {
    log_record = [{{ include "lgtm-stack.gateway.kubernetes.logDropCondition" $lane | quote }}]
  }
  output {
    logs = [{{ .attributesInput }}]
  }
}
{{- end }}
{{- if and .isolation $lane.traceDropRootDbSpans }}
otelcol.processor.filter "trace_drop_{{ .index }}" {
  error_mode = "ignore"
  traces {
    span = ["kind == SPAN_KIND_CLIENT and IsRootSpan() and status.code != STATUS_CODE_ERROR and (attributes[\"db.system\"] != nil or attributes[\"db.system.name\"] != nil)"]
  }
  output {
    traces = [{{ .attributesInput }}]
  }
}
{{- end }}
{{- end -}}

{{/* Validate even when the gateway is rendered as an ingress-only addon. */}}
{{- define "lgtm-stack.gateway.kubernetes.validateTraceDrop" -}}
{{- if hasKey . "traceDropRootDbSpans" -}}
{{- if not (kindIs "bool" .traceDropRootDbSpans) -}}{{ fail "traceDropRootDbSpans must be a boolean" }}{{- end -}}
{{- end -}}
{{- end -}}

{{- define "lgtm-stack.gateway.kubernetes.validateLogDrop" -}}
{{- if hasKey . "logEnvironment" -}}
{{- if not (kindIs "string" .logEnvironment) -}}{{ fail "logEnvironment must be a string" }}{{- end -}}
{{- end -}}
{{- range $field := list "logDropLevels" "logKeepPatterns" -}}
{{- if hasKey $ $field -}}
{{- if not (kindIs "slice" (get $ $field)) -}}{{ fail (printf "%s must be a list of strings" $field) }}{{- end -}}
{{- range get $ $field -}}
{{- if not (kindIs "string" .) -}}{{ fail (printf "%s must be a list of strings" $field) }}{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if hasKey . "allowDropErrorLevels" -}}
{{- if not (kindIs "bool" .allowDropErrorLevels) -}}{{ fail "allowDropErrorLevels must be a boolean" }}{{- end -}}
{{- end -}}
{{- range .logDropLevels -}}
{{- $level := lower . -}}
{{- if not (has $level (list "trace" "debug" "info" "warn" "error" "fatal")) -}}{{ fail (printf "unknown logDropLevels level: %s" .) }}{{- end -}}
{{- if and (has $level (list "error" "fatal")) (not ($.allowDropErrorLevels | default false)) -}}{{ fail "dropping error or fatal requires allowDropErrorLevels: true" }}{{- end -}}
{{- end -}}
{{- end -}}

{{/* Severity wins; a present JSON level prevents falling back to logfmt. */}}
{{- define "lgtm-stack.gateway.kubernetes.logDropCondition" -}}
{{- $levels := list -}}
{{- range .logDropLevels -}}{{- $levels = append $levels (lower .) -}}{{- end -}}
{{- $selected := join "|" $levels -}}
{{- $jsonPresent := `(?i)"level"\s*:\s*"[^"]*"` -}}
{{- $jsonDrop := printf `(?i)"level"\s*:\s*"(%s)"` $selected -}}
{{- $logfmtDrop := printf `(?i)((^|\s)level=(%s)(\s|$)|%s)` $selected (include "lgtm-stack.logPlainPrefix" $selected) -}}
{{- $kept := include "lgtm-stack.logKeptLevels" $levels -}}
{{- $guard := "" -}}
{{- if $kept -}}
{{- $guard = printf ` and not IsMatch(body, %s)` ((printf `(?i)("level"\s*:\s*"(%s)"|(^|\s)level="?(%s)"?(\s|$)|%s)` $kept $kept (include "lgtm-stack.logPlainPrefix" $kept)) | toJson) -}}
{{- end -}}
{{- $condition := printf `(IsMatch(severity_text, %s) or ((severity_text == nil or severity_text == "") and IsString(body)%s and (IsMatch(body, %s) or (not IsMatch(body, %s) and IsMatch(body, %s)))))` ((printf "(?i)^(%s)$" $selected) | toJson) $guard ($jsonDrop | toJson) ($jsonPresent | toJson) ($logfmtDrop | toJson) -}}
{{- range .logKeepPatterns -}}
{{- $condition = printf "%s and not (IsString(body) and IsMatch(body, %s))" $condition (. | toJson) -}}
{{- end -}}
{{- $condition -}}
{{- end -}}

{{/* Kubernetes namespace and tenant stamping. Scope: lane and isolation. */}}
{{- define "lgtm-stack.gateway.kubernetes.normalization" -}}
{{- $lane := .lane -}}
{{- if .isolation }}
{{- $sensitive := "access_token|refresh_token|id_token|input_token|fb_exchange_token|client_secret|api_secret|api_key|apikey|key|token|code|state|secret|password|email|sig|signature|X-Amz-[^=&#?]*|X-Goog-[^=&#?]*" -}}
trace_statements {
  context = "span"
  statements = [
{{- range $attribute := list "url.full" "url.query" "http.url" "http.target" }}
    {{ printf `replace_pattern(attributes[%s], %s, "${1}REDACTED") where attributes[%s] != nil` ($attribute | toJson) ((printf `(?i)((?:^|[?&])(?:%s)=)[^&#]*` $sensitive) | toRawJson) ($attribute | toJson) | quote }},
{{- end }}
  ]
}
{{- end }}
{{- if and .isolation $lane.logEnvironment }}
log_statements {
  context = "resource"
  statements = [{{ printf "set(attributes[\"deployment.environment.name\"], %s) where attributes[\"deployment.environment.name\"] == nil and attributes[\"deployment.environment\"] == nil" ($lane.logEnvironment | toJson) | quote }}]
}
{{- end }}
{{- if $lane.stampNamespace }}
{{/* Overwrite after the filter, which already checked the original namespace: a sender cannot pick the stored one. */}}
{{- if .isolation }}
log_statements {
  context = "resource"
  statements = [{{ printf "set(attributes[\"k8s.namespace.name\"], %s)" ($lane.stampNamespace | toJson) | quote }}]
}
{{/* Only where the sender set a record-level namespace: adding one to every line or span would create a new field. */}}
log_statements {
  context = "log"
  statements = [{{ printf "set(attributes[\"namespace\"], %s) where attributes[\"namespace\"] != nil" ($lane.stampNamespace | toJson) | quote }}]
}
{{- end }}
metric_statements {
  context = "resource"
  statements = [{{ printf "set(attributes[\"k8s.namespace.name\"], %s)" ($lane.stampNamespace | toJson) | quote }}]
}
metric_statements {
  context = "datapoint"
  statements = [{{ printf "set(attributes[\"namespace\"], %s)" ($lane.stampNamespace | toJson) | quote }}]
}
{{- if .isolation }}
trace_statements {
  context = "resource"
  statements = [{{ printf "set(attributes[\"k8s.namespace.name\"], %s)" ($lane.stampNamespace | toJson) | quote }}]
}
trace_statements {
  context = "span"
  statements = [{{ printf "set(attributes[\"namespace\"], %s) where attributes[\"namespace\"] != nil" ($lane.stampNamespace | toJson) | quote }}]
}
{{- end }}
{{- end }}
{{- if .isolation }}
log_statements {
  context = "resource"
  statements = [{{ printf "set(attributes[\"tenant\"], %s)" ($lane.id | toJson) | quote }}]
}
{{- end }}
metric_statements {
  context = "resource"
  statements = [{{ printf "set(attributes[\"tenant\"], %s)" ($lane.id | toJson) | quote }}]
}
metric_statements {
  context = "datapoint"
  statements = ["set(attributes[\"namespace\"], resource.attributes[\"k8s.namespace.name\"]) where attributes[\"namespace\"] == nil and resource.attributes[\"k8s.namespace.name\"] != nil"]
}
{{- if .isolation }}
trace_statements {
  context = "resource"
  statements = [{{ printf "set(attributes[\"tenant\"], %s)" ($lane.id | toJson) | quote }}]
}
{{- end }}
{{- end -}}
