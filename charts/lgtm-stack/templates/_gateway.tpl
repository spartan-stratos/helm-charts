{{/* Application-mode receiver checks retain the original parent tenant. Scope: root, tenant, receiver. */}}
{{- define "lgtm-stack.gateway.validateApplicationReceiver" -}}
{{- $mode := include "lgtm-stack.receiverMode" (list .root .receiver) }}
{{- if eq $mode "kubernetes" }}
{{- include "lgtm-stack.gateway.kubernetes.validateNamespaces" . }}
{{- end }}
{{- end -}}

{{/* Preserve global lane order and dispatch once at the platform boundary. Scope: root. */}}
{{- define "lgtm-stack.gateway.config" -}}
{{- $root := . -}}
{{- $events := $root.Values.gateway.kubernetesEvents.enabled -}}
{{- if not (kindIs "bool" $events) -}}{{ fail "gateway.kubernetesEvents.enabled must be a boolean" }}{{- end -}}
{{- if and $events (not $root.Values.tenantIsolation.enabled) -}}{{ fail "gateway.kubernetesEvents.enabled requires tenantIsolation.enabled: true" }}{{- end -}}
{{- $claimed := dict -}}
{{- range $index, $lane := (include "lgtm-stack.gatewayLanes" $root | fromYamlArray) -}}
{{- if $index }}{{ "\n" }}{{- end -}}
{{- if and (hasKey $lane "mode") (eq $lane.mode "ecs") }}
{{- include "lgtm-stack.gateway.ecs.pipeline" (dict "root" $root "lane" $lane "index" $index) }}
{{- else }}
{{- include "lgtm-stack.gateway.kubernetes.pipeline" (dict "root" $root "lane" $lane "index" $index) }}
{{- if and $events (not $lane.stampNamespace) }}
{{- $namespaces := list -}}
{{- $seen := get $claimed $lane.id | default dict -}}
{{- range $lane.namespaces -}}
{{- if not (hasKey $seen .) -}}
{{- $namespaces = append $namespaces . -}}
{{- $_ := set $seen . true -}}
{{- end -}}
{{- end -}}
{{- $_ := set $claimed $lane.id $seen -}}
{{- if $namespaces }}
{{ include "lgtm-stack.gateway.kubernetes.events" (dict "lane" $lane "index" $index "namespaces" $namespaces) | indent 6 }}
{{- end }}
{{- end }}
{{- end }}
{{- end }}
{{- end -}}

{{- define "lgtm-stack.receiverMode" -}}
{{- $root := index . 0 -}}
{{- $receiver := index . 1 -}}
{{- $mode := "kubernetes" -}}
{{- if hasKey $receiver "mode" -}}
{{- if not (kindIs "string" $receiver.mode) -}}{{ fail "receiver mode must be kubernetes or ecs" }}{{- end -}}
{{- if not (has $receiver.mode (list "kubernetes" "ecs")) -}}{{ fail "receiver mode must be kubernetes or ecs" }}{{- end -}}
{{- $mode = $receiver.mode -}}
{{- end -}}
{{- if eq $mode "kubernetes" -}}
{{- include "lgtm-stack.gateway.kubernetes.validateReceiver" (dict "root" $root "receiver" $receiver) -}}
{{- else -}}
{{- include "lgtm-stack.gateway.ecs.validateReceiver" (dict "root" $root "receiver" $receiver) -}}
{{- end -}}
{{- $mode -}}
{{- end -}}

{{/* Flatten receivers so legacy tenants retain their lane index and rendered names. */}}
{{- define "lgtm-stack.gatewayLanes" -}}
{{- $root := . -}}
{{- $lanes := list -}}
{{- $defaults := dict -}}
{{- if hasKey .Values "receiverDefaults" -}}
{{- if not (kindIs "map" .Values.receiverDefaults) -}}{{ fail "receiverDefaults must be a map" }}{{- end -}}
{{- $defaults = .Values.receiverDefaults -}}
{{- end -}}
{{- range $name, $settings := $defaults -}}
{{- if not (kindIs "map" $settings) -}}{{ fail (printf "receiverDefaults.%s must be a map" $name) }}{{- end -}}
{{- range $key, $_ := $settings -}}
{{- if not (has $key (list "logEnvironment" "logDropLevels" "logKeepPatterns" "allowDropErrorLevels" "traceDropRootDbSpans")) -}}{{ fail (printf "unsupported key receiverDefaults.%s.%s" $name $key) }}{{- end -}}
{{- end -}}
{{- $matched := false -}}
{{- range $root.Values.tenants -}}
{{- range .receivers -}}
{{- if eq .name $name -}}{{- $matched = true -}}{{- end -}}
{{- end -}}
{{- end -}}
{{- if not $matched -}}{{ fail (printf "receiverDefaults.%s matches no receiver" $name) }}{{- end -}}
{{- end -}}
{{- range .Values.tenants -}}
{{- $tenant := . -}}
{{- range $key := list "mode" "environment" "ecs" -}}
{{- if hasKey $tenant $key -}}{{ fail (printf "legacy tenant-level %s is unsupported; use nested receivers" $key) }}{{- end -}}
{{- end -}}
{{- if hasKey . "receivers" -}}
{{- range .receivers -}}
{{- $mode := include "lgtm-stack.receiverMode" (list $root .) -}}
{{- $ingress := true -}}
{{- if hasKey . "ingress" -}}{{- $ingress = .ingress -}}{{- end -}}
{{- if eq $mode "ecs" -}}
{{- $lanes = append $lanes (dict "id" $tenant.id "name" .name "port" .port "path" (.path | default (printf "/%s/%s" $tenant.id .name)) "ingress" $ingress "mode" $mode "environment" .environment "ecs" .ecs "htpasswdSecret" .htpasswdSecret) -}}
{{- if hasKey . "traceDropRootDbSpans" -}}{{ fail "ECS receivers must not set traceDropRootDbSpans" }}{{- end -}}
{{- else -}}
{{- $receiver := deepCopy . -}}
{{- range $key, $value := (get $defaults .name | default dict) -}}
{{- if not (hasKey $receiver $key) -}}{{- $_ := set $receiver $key (deepCopy $value) -}}{{- end -}}
{{- end -}}
{{- include "lgtm-stack.gateway.kubernetes.validateLogDrop" $receiver -}}
{{- $lanes = append $lanes (dict "id" $tenant.id "name" .name "port" .port "path" (.path | default (printf "/%s/%s" $tenant.id .name)) "ingress" $ingress "namespaces" .namespaces "stampNamespace" (.stampNamespace | default "") "htpasswdSecret" (.htpasswdSecret | default dict)) -}}
{{- include "lgtm-stack.gateway.kubernetes.validateTraceDrop" $receiver -}}
{{- $_ := set (last $lanes) "traceDropRootDbSpans" ($receiver.traceDropRootDbSpans | default false) -}}
{{- $_ := set (last $lanes) "logDropLevels" ($receiver.logDropLevels | default list) -}}
{{- $_ := set (last $lanes) "logKeepPatterns" ($receiver.logKeepPatterns | default list) -}}
{{- $_ := set (last $lanes) "logEnvironment" ($receiver.logEnvironment | default "") -}}
{{- end -}}
{{- end -}}
{{- else -}}
{{- include "lgtm-stack.gateway.kubernetes.validateLogDrop" . -}}
{{- $lanes = append $lanes (dict "id" .id "name" .id "port" .port "path" (printf "/%s" .id) "ingress" true "namespaces" .namespaces "htpasswdSecret" (.htpasswdSecret | default dict)) -}}
{{- include "lgtm-stack.gateway.kubernetes.validateTraceDrop" . -}}
{{- $_ := set (last $lanes) "traceDropRootDbSpans" (.traceDropRootDbSpans | default false) -}}
{{- $_ := set (last $lanes) "logDropLevels" (.logDropLevels | default list) -}}
{{- $_ := set (last $lanes) "logKeepPatterns" (.logKeepPatterns | default list) -}}
{{- $_ := set (last $lanes) "logEnvironment" (.logEnvironment | default "") -}}
{{- end -}}
{{- end -}}
{{- toYaml $lanes -}}
{{- end -}}
