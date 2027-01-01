{{/* Mutate the shared tenants so validation and child Applications use the same defaults. */}}
{{- define "lgtm-stack.expandTenants" -}}
{{- $defaults := dict -}}
{{- if hasKey .Values "tenantDefaults" -}}
{{- if not (kindIs "map" .Values.tenantDefaults) -}}{{ fail "tenantDefaults must be a map" }}{{- end -}}
{{- $defaults = .Values.tenantDefaults -}}
{{- end -}}
{{- range $key, $_ := $defaults -}}
{{- if not (has $key (list "htpasswdSecretStore" "grafanaGroups")) -}}{{ fail (printf "unsupported key tenantDefaults.%s" $key) }}{{- end -}}
{{- end -}}
{{- if hasKey $defaults "htpasswdSecretStore" -}}
{{- $store := $defaults.htpasswdSecretStore -}}
{{- if not (kindIs "map" $store) -}}{{ fail "tenantDefaults.htpasswdSecretStore requires string name and kind" }}{{- end -}}
{{- if or (ne (len $store) 2) (not (kindIs "string" $store.name)) (not (kindIs "string" $store.kind)) -}}{{ fail "tenantDefaults.htpasswdSecretStore requires string name and kind" }}{{- end -}}
{{- if or (empty $store.name) (empty $store.kind) -}}{{ fail "tenantDefaults.htpasswdSecretStore requires string name and kind" }}{{- end -}}
{{- end -}}
{{- if and (hasKey $defaults "grafanaGroups") (not (kindIs "bool" $defaults.grafanaGroups)) -}}{{ fail "tenantDefaults.grafanaGroups must be a boolean" }}{{- end -}}
{{- /* Folded before the defaults so added receivers derive the same credentials as listed ones. */ -}}
{{- range $id, $extra := .Values.tenantsById -}}
{{- if and (kindIs "map" $extra) (or (hasKey $extra "create") (hasKey $extra "namespaces") (hasKey $extra "receivers") (hasKey $extra "slackRoutes")) -}}
{{- if hasKey $extra "create" -}}
{{- if not (kindIs "bool" $extra.create) -}}{{ fail (printf "tenantsById.%s.create must be true when set" $id) }}{{- end -}}
{{- if not $extra.create -}}{{ fail (printf "tenantsById.%s.create must be true when set" $id) }}{{- end -}}
{{- end -}}
{{- $tenant := dict -}}
{{- range $candidate := $.Values.tenants -}}
{{- if eq (toString $candidate.id) $id -}}{{- $tenant = $candidate -}}{{- end -}}
{{- end -}}
{{- if hasKey $extra "create" -}}
{{- if $tenant -}}{{ fail (printf "tenantsById.%s has create: true but the tenant is already in tenants" $id) }}{{- end -}}
{{- range $key, $_ := $extra -}}
{{- if not (has $key (list "create" "namespaces" "ruleNamespaces" "logRules" "grafana" "receivers" "alerting" "slackRoutes")) -}}{{ fail (printf "unsupported key tenantsById.%s.%s" $id $key) }}{{- end -}}
{{- end -}}
{{- $tenant = dict "id" $id -}}
{{- range $key := list "namespaces" "ruleNamespaces" "logRules" "grafana" -}}
{{- if hasKey $extra $key -}}{{- $_ := set $tenant $key (deepCopy (get $extra $key)) -}}{{- end -}}
{{- end -}}
{{- $_ := set $.Values "tenants" (append ($.Values.tenants | default list) $tenant) -}}
{{- else -}}
{{- if not $tenant -}}{{ fail (printf "tenantsById.%s is not a tenant id in tenants" $id) }}{{- end -}}
{{- end -}}
{{- if hasKey $extra "namespaces" -}}
{{- if not (kindIs "slice" $extra.namespaces) -}}{{ fail (printf "tenantsById.%s.namespaces must be a list" $id) }}{{- end -}}
{{- if not (hasKey $extra "create") -}}
{{- $targets := list (list $tenant "namespaces") -}}
{{- if hasKey $tenant "ruleNamespaces" -}}{{- $targets = append $targets (list $tenant "ruleNamespaces") -}}{{- end -}}
{{- if and (kindIs "map" $tenant.grafana) (hasKey ($tenant.grafana | default dict) "linkNamespaces") -}}{{- $targets = append $targets (list $tenant.grafana "linkNamespaces") -}}{{- end -}}
{{- range $namespace := $extra.namespaces -}}
{{- range $target := $targets -}}
{{- $map := index $target 0 -}}
{{- $key := index $target 1 -}}
{{- if not (has $namespace (get $map $key | default list)) -}}{{- $_ := set $map $key (append (get $map $key | default list) $namespace) -}}{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if hasKey $extra "receivers" -}}
{{- if not (kindIs "map" $extra.receivers) -}}{{ fail (printf "tenantsById.%s.receivers must be a map" $id) }}{{- end -}}
{{- range $name, $value := $extra.receivers -}}
{{- if not (kindIs "map" $value) -}}{{ fail (printf "tenantsById.%s.receivers.%s must be a map" $id $name) }}{{- end -}}
{{- if hasKey $value "name" -}}{{ fail (printf "tenantsById.%s.receivers.%s must not set name" $id $name) }}{{- end -}}
{{- range $listed := $tenant.receivers -}}
{{- if eq (toString $listed.name) $name -}}{{ fail (printf "tenantsById.%s.receivers.%s already exists on the tenant" $id $name) }}{{- end -}}
{{- end -}}
{{- /* set on a copy, not merge: merge can drop false and zero values. */ -}}
{{- $_ := set $tenant "receivers" (append ($tenant.receivers | default list) (set (deepCopy $value) "name" $name)) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if $defaults -}}
{{- $derived := dict -}}
{{- range $tenant := .Values.tenants -}}
{{- if kindIs "string" $tenant.id -}}
{{- if hasKey $defaults "htpasswdSecretStore" -}}
{{- range $receiver := $tenant.receivers -}}
{{- if and (kindIs "string" $receiver.name) (not (hasKey $receiver "htpasswdSecret")) (not (hasKey $receiver "htpasswdExternalSecret")) -}}
{{- $lane := printf "%s-%s" $tenant.id $receiver.name -}}
{{- if ne (get $derived $lane | default $tenant.id) $tenant.id -}}{{ fail (printf "tenantDefaults derives the same credential %s for tenants %s and %s; set htpasswdSecret on one receiver" $lane (get $derived $lane) $tenant.id) }}{{- end -}}
{{- $_ := set $derived $lane $tenant.id -}}
{{- $_ := set $receiver "htpasswdSecret" (dict "name" (printf "%s-%s-otlp" $tenant.id $receiver.name) "key" "htpasswd") -}}
{{- $_ := set $receiver "htpasswdExternalSecret" (dict "secretStore" (deepCopy $defaults.htpasswdSecretStore) "remoteKey" (printf "lgtm/tenants/%s-%s/otlp-basic-auth" $tenant.id $receiver.name) "property" "htpasswd") -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if and ($defaults.grafanaGroups | default false) (kindIs "map" $tenant.grafana) -}}
{{- range $role := list "viewer" "editor" -}}
{{- $key := printf "%ss" $role -}}
{{- if not (hasKey $tenant.grafana $key) -}}{{- $_ := set $tenant.grafana $key (list (printf "%s-%s" $tenant.id $role)) -}}{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/* Reject removed switches even when explicitly set to false. */}}
{{- define "lgtm-stack.validateRemovedGrafanaKeys" -}}
{{- $flat := dig "flat" false .Values.grafana.orgMapping -}}
{{- if not (kindIs "bool" $flat) -}}{{ fail "grafana.orgMapping.flat must be a boolean" }}{{- end -}}
{{- /* Omit the default from forwarded values to preserve the default-off render contract. */ -}}
{{- if not $flat -}}{{- $_ := unset .Values.grafana.orgMapping "flat" -}}{{- end -}}
{{- range $key := list "orgMapping" "tenantFolders" "tenantDashboards" -}}
{{- if hasKey (index $.Values.grafana $key | default dict) "enabled" -}}
{{- fail (printf "grafana.%s.enabled was removed in 0.13.0: org mapping is now on when a tenant has grafana.viewers or grafana.editors groups; delete the key" $key) -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{- define "lgtm-stack.retireLanes" -}}
{{- if not (kindIs "slice" .Values.retiredLanes) -}}{{ fail "retiredLanes must be a list" }}{{- end -}}
{{- $retired := dict -}}
{{- range $entry := .Values.retiredLanes -}}
{{- if not (kindIs "map" $entry) -}}{{ fail "retiredLanes entries must be maps with exactly id and env" }}{{- end -}}
{{- if or (ne (len $entry) 2) (not (hasKey $entry "id")) (not (hasKey $entry "env")) -}}{{ fail "retiredLanes entries must be maps with exactly id and env" }}{{- end -}}
{{- range $key := list "id" "env" -}}
{{- $value := get $entry $key -}}
{{- if or (not (kindIs "string" $value)) (not (regexMatch "^[a-z0-9]([a-z0-9-]*[a-z0-9])?$" (toString $value))) (gt (len (toString $value)) 63) -}}{{ fail (printf "retiredLanes %s must be a DNS-1123 label string" $key) }}{{- end -}}
{{- end -}}
{{- $envs := get $retired $entry.id | default dict -}}
{{- if hasKey $envs $entry.env -}}{{ fail (printf "retiredLanes lists %s/%s more than once" $entry.id $entry.env) }}{{- end -}}
{{- $_ := set $envs $entry.env true -}}
{{- $_ := set $retired $entry.id $envs -}}
{{- end -}}
{{- if $retired -}}
{{- $tenants := list -}}
{{- $allGone := list -}}
{{- $removed := dict -}}
{{- range $tenant := .Values.tenants -}}
{{- $envs := get $retired $tenant.id | default dict -}}
{{- $keep := true -}}
{{- if $envs -}}
{{- if not (kindIs "slice" $tenant.receivers) -}}{{ fail (printf "retiredLanes tenant %s requires a receivers list" $tenant.id) }}{{- end -}}
{{- $receivers := list -}}
{{- $stored := list -}}
{{- $sent := list -}}
{{- $gone := list -}}
{{- $matched := false -}}
{{- range $receiver := $tenant.receivers -}}
{{- $namespaces := $receiver.namespaces | default list -}}
{{- $storage := $namespaces -}}
{{- if $receiver.stampNamespace -}}{{- $storage = list $receiver.stampNamespace -}}{{- end -}}
{{- if hasKey $envs $receiver.name -}}
{{- $matched = true -}}
{{- $gone = concat $gone $storage $namespaces -}}
{{- with (get $.Values.tenantsById $tenant.id) -}}
{{- if kindIs "map" .receivers -}}{{- $_ := unset .receivers $receiver.name -}}{{- end -}}
{{- end -}}
{{- else -}}
{{- $receivers = append $receivers $receiver -}}
{{- $stored = concat $stored $storage -}}
{{- $sent = concat $sent $namespaces -}}
{{- end -}}
{{- end -}}
{{- if $matched -}}
{{- $gone = uniq $gone -}}
{{- range $namespace := $stored -}}{{- $gone = without $gone $namespace -}}{{- end -}}
{{- $allGone = concat $allGone $gone -}}
{{- $extra := get $.Values.tenantsById $tenant.id | default dict -}}
{{- if kindIs "map" $extra.slackRoutes -}}
{{- range $name, $route := $extra.slackRoutes -}}
{{- if and (kindIs "map" $route) (kindIs "slice" $route.namespaces) -}}
{{- $left := list -}}
{{- range $namespace := $route.namespaces -}}
{{- if not (has $namespace $gone) -}}{{- $left = append $left $namespace -}}{{- end -}}
{{- end -}}
{{- if $left -}}{{- $_ := set $route "namespaces" $left -}}{{- else -}}{{- $_ := unset $extra.slackRoutes $name -}}{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if empty $receivers -}}
{{- $keep = false -}}
{{- $_ := set $removed $tenant.id true -}}
{{- $_ := unset $.Values.tenantsById $tenant.id -}}
{{- else -}}
{{- $_ := set $tenant "receivers" $receivers -}}
{{- $targets := list (list $tenant "namespaces") (list $tenant "ruleNamespaces") -}}
{{- if kindIs "map" $tenant.grafana -}}{{- $targets = append $targets (list $tenant.grafana "linkNamespaces") -}}{{- end -}}
{{- range $target := $targets -}}
{{- $map := index $target 0 -}}{{- $key := index $target 1 -}}
{{- if hasKey $map $key -}}
{{- $filtered := list -}}
{{- range $namespace := get $map $key -}}
{{- if or (not (has $namespace $gone)) (and (eq $key "namespaces") (has $namespace $sent)) -}}{{- $filtered = append $filtered $namespace -}}{{- end -}}
{{- end -}}
{{- $_ := set $map $key $filtered -}}
{{- end -}}
{{- end -}}
{{- if empty $tenant.ruleNamespaces -}}
{{- $_ := unset $tenant "ruleNamespaces" -}}
{{- $rules := list -}}
{{- range $namespace := $tenant.namespaces -}}
{{- if not (has $namespace $gone) -}}{{- $rules = append $rules $namespace -}}{{- end -}}
{{- end -}}
{{- if $rules -}}{{- $_ := set $tenant "ruleNamespaces" $rules -}}{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if $keep -}}{{- $tenants = append $tenants $tenant -}}{{- end -}}
{{- end -}}
{{- $_ := set .Values "tenants" $tenants -}}
{{- $routes := list -}}
{{- range $route := .Values.alerting.slack.tenantRoutes -}}
{{- $keep := true -}}
{{- if hasKey $route "namespaces" -}}
{{- $namespaces := list -}}
{{- range $namespace := $route.namespaces -}}
{{- if not (has $namespace $allGone) -}}{{- $namespaces = append $namespaces $namespace -}}{{- end -}}
{{- end -}}
{{- $_ := set $route "namespaces" $namespaces -}}
{{- $keep = not (empty $namespaces) -}}
{{- else if hasKey $removed (toString (get ($route.matchers | default dict) "tenant")) -}}
{{- $keep = false -}}
{{- end -}}
{{- if $keep -}}{{- $routes = append $routes $route -}}{{- end -}}
{{- end -}}
{{- $_ := set .Values.alerting.slack "tenantRoutes" $routes -}}
{{- end -}}
{{- end -}}

{{- define "lgtm-stack.validateRemovedTenants" -}}
{{- if not (kindIs "slice" .Values.removedTenants) -}}{{ fail "removedTenants must be a list" }}{{- end -}}
{{- $seen := dict -}}
{{- range $entry := .Values.removedTenants -}}
{{- $id := $entry -}}
{{- if kindIs "map" $entry -}}
{{- if or (ne (len $entry) 2) (not (hasKey $entry "id")) (not (hasKey $entry "orgId")) -}}{{ fail "removedTenants maps must contain exactly id and orgId" }}{{- end -}}
{{- $id = $entry.id -}}
{{- if not (regexMatch "^(float32|float64|int|int32|int64|uint|uint32|uint64)$" (kindOf $entry.orgId)) -}}{{ fail "removedTenants orgId must be a whole number of at least 2" }}{{- end -}}
{{- $orgId := float64 $entry.orgId -}}
{{- if or (lt $orgId 2.0) (ne $orgId (floor $orgId)) -}}{{ fail "removedTenants orgId must be a whole number of at least 2" }}{{- end -}}
{{- end -}}
{{- if or (not (kindIs "string" $id)) (not (regexMatch "^[a-z0-9]([a-z0-9-]*[a-z0-9])?$" (toString $id))) (gt (len (toString $id)) 30) -}}{{ fail "removedTenants entries must be DNS-1123 label strings of at most 30 characters" }}{{- end -}}
{{- if hasKey $seen $id -}}{{ fail (printf "removedTenants lists %s more than once" $id) }}{{- end -}}
{{- $_ := set $seen $id true -}}
{{- range $tenant := $.Values.tenants -}}
{{- if eq (toString $tenant.id) $id -}}{{ fail (printf "removedTenants entry %s is still a live tenant" $id) }}{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/* Mapping applies to all tenants when any tenant declares Grafana groups. */}}
{{- define "lgtm-stack.orgMapping" -}}
{{- $flat := dig "flat" false .Values.grafana.orgMapping -}}
{{- if not (kindIs "bool" $flat) -}}{{ fail "grafana.orgMapping.flat must be a boolean" }}{{- end -}}
{{- if not $flat -}}{{- $_ := unset .Values.grafana.orgMapping "flat" -}}{{- end -}}
{{- $active := false -}}
{{- range .Values.tenants -}}
{{- $grafana := .grafana | default dict -}}
{{- if or $grafana.viewers $grafana.editors -}}{{- $active = true -}}{{- end -}}
{{- end -}}
{{- if $active -}}true{{- end -}}
{{- end -}}

{{/* Dashboard providers require the org provisioned by org mapping. */}}
{{- define "lgtm-stack.validateTenantDashboards" -}}
{{- $sharedPodOrg := .Values.alerting.slack.sharedPodDashboardOrgId -}}
{{- if or (kindIs "string" $sharedPodOrg) (not (regexMatch "^[0-9]+$" (toString $sharedPodOrg))) -}}{{ fail "alerting.slack.sharedPodDashboardOrgId must be a non-negative integer" }}{{- end -}}
{{- $mapping := include "lgtm-stack.orgMapping" . -}}
{{- include "lgtm-stack.validateEcsDashboards" . -}}
{{- range .Values.tenants -}}
{{- $g := .grafana | default dict -}}
{{- if hasKey $g "linkOrgId" -}}
{{- if or (kindIs "string" $g.linkOrgId) (not (regexMatch "^[1-9][0-9]*$" (toString $g.linkOrgId))) -}}{{ fail "tenants[].grafana.linkOrgId must be a positive integer" }}{{- end -}}
{{- if and (hasKey $g "orgId") (ne (toString $g.orgId) (toString $g.linkOrgId)) -}}{{ fail "tenants[].grafana.linkOrgId must match orgId when both are set" }}{{- end -}}
{{- end -}}
{{- if and (hasKey $g "tenantLogsLink") (not (kindIs "bool" $g.tenantLogsLink)) -}}{{ fail "tenants[].grafana.tenantLogsLink must be a boolean" }}{{- end -}}
{{- if and (hasKey $g "podDashboard") (not (kindIs "bool" $g.podDashboard)) -}}{{ fail "tenants[].grafana.podDashboard must be a boolean" }}{{- end -}}
{{- if and (dig "podDashboard" false $g) (not (or (hasKey $g "orgId") (hasKey $g "linkOrgId"))) -}}{{ fail "tenants[].grafana.podDashboard requires tenants[].grafana.orgId or tenants[].grafana.linkOrgId" }}{{- end -}}
{{- if and (hasKey (.grafana | default dict) "orgId") (not $mapping) -}}
{{- if dig "flat" false $.Values.grafana.orgMapping -}}
{{- fail "tenants[].grafana.orgId requires tenant Grafana viewers or editors groups; dashboards need the organization from the tenant-orgs job" -}}
{{- end -}}
{{- fail "tenants[].grafana.orgId requires tenant Grafana viewers or editors groups; dashboards need the organization and folder from the tenant-orgs job" -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{- define "lgtm-stack.validateSettleSeconds" -}}
{{- $mapping := include "lgtm-stack.orgMapping" . -}}
{{- if $mapping -}}
{{- $settle := dig "settleSeconds" 120 .Values.grafana.orgMapping -}}
{{- if not (regexMatch "^[0-9]+$" (toString $settle)) -}}
{{- fail "grafana.orgMapping.settleSeconds must be a non-negative integer" -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/* "true" when the tenant opts in to the ECS dashboard source (grafana.ecsDashboards.enabled). */}}
{{- define "lgtm-stack.ecsDashboards" -}}
{{- $g := .grafana | default dict -}}
{{- if and (kindIs "map" ($g.ecsDashboards | default dict)) (eq (dig "enabled" false ($g.ecsDashboards | default dict)) true) -}}true{{- end -}}
{{- end -}}

{{/* Where an ECS tenant's dashboards ConfigMap is projected; the volume mount and the file provider both use it. */}}
{{- define "lgtm-stack.ecsDashboardsPath" -}}
{{- printf "/var/lib/grafana-tenant-dashboards/%s" . -}}
{{- end -}}

{{/* ECS dashboard source: opt-in, no sidecar, so the tenant needs its own org, own groups and no namespaces. */}}
{{- define "lgtm-stack.validateEcsDashboards" -}}
{{- $orgIds := dict -}}
{{- range $tenant := .Values.tenants -}}
{{- $g := $tenant.grafana | default dict -}}
{{- if hasKey $g "ecsDashboards" -}}
{{- if not (kindIs "map" $g.ecsDashboards) -}}{{ fail (printf "tenants[%s].grafana.ecsDashboards must be a map" $tenant.id) }}{{- end -}}
{{- range $key, $_ := $g.ecsDashboards -}}
{{- if ne $key "enabled" -}}{{ fail (printf "tenants[%s].grafana.ecsDashboards has unknown key %s; only enabled is supported" $tenant.id $key) }}{{- end -}}
{{- end -}}
{{- if not (kindIs "bool" (dig "enabled" false $g.ecsDashboards)) -}}{{ fail (printf "tenants[%s].grafana.ecsDashboards.enabled must be a boolean" $tenant.id) }}{{- end -}}
{{- end -}}
{{- if include "lgtm-stack.ecsDashboards" $tenant -}}
{{- if or (not (hasKey $g "orgId")) (kindIs "string" $g.orgId) (not (regexMatch "^[1-9][0-9]*$" (toString $g.orgId))) -}}{{ fail "tenants[].grafana.ecsDashboards requires tenants[].grafana.orgId to be a positive integer" }}{{- end -}}
{{- if eq (toString $g.orgId) "1" -}}{{ fail "tenants[].grafana.orgId must not be 1" }}{{- end -}}
{{- if hasKey $orgIds (toString $g.orgId) -}}{{ fail "tenants[].grafana.orgId must be unique across tenants" }}{{- end -}}
{{- if $tenant.namespaces -}}{{ fail "tenants[].grafana.ecsDashboards cannot be combined with tenants[].namespaces" }}{{- end -}}
{{- if $tenant.ruleNamespaces -}}{{ fail "tenants[].grafana.ecsDashboards cannot be combined with tenants[].ruleNamespaces" }}{{- end -}}
{{- if not (or $g.viewers $g.editors) -}}{{ fail "tenants[].grafana.ecsDashboards requires the tenant's own grafana.viewers or grafana.editors groups" }}{{- end -}}
{{- end -}}
{{- if hasKey $g "orgId" -}}{{- $_ := set $orgIds (toString $g.orgId) true -}}{{- end -}}
{{- end -}}
{{- end -}}

{{- define "lgtm-stack.hasTenantDashboards" -}}
{{- range .Values.tenants -}}
{{- if hasKey (.grafana | default dict) "orgId" -}}true{{- end -}}
{{- end -}}
{{- end -}}

{{/*
Deep merge (list dst src): src wins key by key, including false, "" and null, which sprig's mergeOverwrite would skip.
A null reaches the upstream chart as null, so it still deletes that chart's default. Mutates dst.
*/}}
{{- define "lgtm-stack.merge" -}}
{{- $dst := index . 0 -}}
{{- range $k, $v := index . 1 -}}
{{- if and (kindIs "map" $v) (kindIs "map" (index $dst $k)) -}}
{{- include "lgtm-stack.merge" (list (index $dst $k) $v) -}}
{{- else -}}
{{- $_ := set $dst $k (deepCopy $v) -}}
{{- end -}}
{{- end -}}
{{- end -}}


{{/* Nested map from a dotted path: (list "a.b" $leaf) -> {a: {b: $leaf}}; "" returns $leaf */}}
{{- define "lgtm-stack.atPath" -}}
{{- $out := index . 1 -}}
{{- if index . 0 -}}
{{- range reverse (splitList "." (index . 0)) -}}
{{- $out = dict . $out -}}
{{- end -}}
{{- end -}}
{{- toYaml $out -}}
{{- end -}}

{{/*
The components: Application name, Helm release, sync wave, preset files, where each chart takes nodeSelector and
tolerations, and the diffs ArgoCD must ignore. Returned as YAML; keys match .Values.components.
*/}}
{{- define "lgtm-stack.components" -}}
prometheusOperatorCrds:
  app: prometheus-operator-crds
  wave: 20
  presets: []
  placement: []
kubePrometheusStack:
  app: kube-prometheus-stack
  wave: 30
  presets: [kube-prometheus-stack.yaml]
  placement:
    - prometheus.prometheusSpec
    - alertmanager.alertmanagerSpec
  # Stateless: follow edgePlacement
  edgePlacement:
    - prometheusOperator
    - prometheusOperator.admissionWebhooks.patch
    - kube-state-metrics
  # node-exporter is absent: it is a DaemonSet reading its own node, so it takes only tolerations (generated below)
  # The admission Jobs patch the webhook caBundle after sync
  ignoreDifferences:
    - group: admissionregistration.k8s.io
      kind: MutatingWebhookConfiguration
      jqPathExpressions: ['.webhooks[]?.clientConfig.caBundle']
    - group: admissionregistration.k8s.io
      kind: ValidatingWebhookConfiguration
      jqPathExpressions: ['.webhooks[]?.clientConfig.caBundle']
grafana:
  app: grafana
  wave: 40
  presets: [grafana.yaml]
  placement: [""]
  # The chart makes a new random admin password on every render when no existing Secret is set; keep the first one
  ignoreDifferences:
    - kind: Secret
      name: grafana
      jsonPointers: [/data]
    - group: apps
      kind: Deployment
      name: grafana
      jqPathExpressions: ['.spec.template.metadata.annotations."checksum/secret"']
loki:
  app: loki
  wave: 50
  presets: [loki.yaml]
  placement: [singleBinary]
# The DaemonSet tails logs on its own node, so it must run on every node: it takes placement's tolerations
# (generated below), never its nodeSelector
alloy:
  app: alloy
  wave: 52
  presets: [alloy.yaml]
  placement: []
tempo:
  app: tempo
  wave: 60
  presets: [tempo.yaml]
  placement: [""]
alloyGateway:
  app: alloy-gateway
  wave: 53
  presets: [alloy-gateway.yaml]
  placement: []
  edgePlacement: [controller]
opentelemetryOperator:
  app: opentelemetry-operator
  wave: 61
  presets: [opentelemetry-operator.yaml]
  placement: []
  edgePlacement: [""]
  # The chart generates the webhook cert on every render; as a plain resource (hook annotations nulled below) ArgoCD
  # creates it once and keeps it with the matching caBundle. The nulls survive only in helm.values: in valuesObject
  # they are dropped, the hooks stay, and every sync makes a new cert that no longer matches the caBundle.
  valuesAsString: true
  ignoreDifferences:
    - group: admissionregistration.k8s.io
      kind: MutatingWebhookConfiguration
      jqPathExpressions: ['.webhooks[]?.clientConfig.caBundle']
    - group: admissionregistration.k8s.io
      kind: ValidatingWebhookConfiguration
      jqPathExpressions: ['.webhooks[]?.clientConfig.caBundle']
    - kind: Secret
      name: opentelemetry-operator-controller-manager-service-cert
      jsonPointers: [/data]
    - group: apiextensions.k8s.io
      kind: CustomResourceDefinition
      name: opentelemetrycollectors.opentelemetry.io
      jsonPointers: [/spec/conversion/webhook/clientConfig/caBundle]
{{- end -}}

{{/* Addons: Application name, sync wave, manifest files (or dashboards: ConfigMaps from files/dashboards) */}}
{{- define "lgtm-stack.addons" -}}
clusterInfo:
  app: cluster-info
  wave: 10
  files: [cluster-info.yaml]
networkPolicy:
  app: network-policy
  wave: 10
  files: []
gateway:
  app: gateway
  wave: 54
  files: []
gatewayConfig:
  app: alloy-gateway
  wave: 55
  files: []
tenantRules:
  app: tenant-rules
  wave: 32
  files: []
logRules:
  app: log-rules
  wave: 49
  files: []
tenantOrgs:
  app: grafana-tenant-orgs
  wave: 61
  files: []
# One ConfigMap per files/dashboards/<folder>/<name>.json; the Grafana sidecar loads them, so no ordering is needed
dashboards:
  app: dashboards
  wave: 41
  dashboards: true
# Needs the PrometheusRule CRD
pvcFillRules:
  app: pvc-fill-rules
  wave: 31
  files: [pvc-fill-rules.yaml]
# Loki, Tempo or Alloy dropping data
stackRules:
  app: stack-rules
  wave: 35
  files: [stack-rules.yaml]
# Rendered from alerting.rules.services / .workloads; need the PrometheusRule CRD
serviceRules:
  app: service-rules
  wave: 33
  rules: services
workloadRules:
  app: workload-rules
  wave: 34
  rules: workloads
# Needs the AlertmanagerConfig CRD and the Alertmanager
alertmanagerConfig:
  app: alertmanager-config
  wave: 32
  files: [alertmanager-slack.yaml]
grafanaDatasources:
  app: grafana-datasources
  wave: 51
  files: [grafana-datasource-loki.yaml, grafana-datasource-tempo.yaml]
grafanaDatasourcesLegacy:
  app: grafana-datasources-legacy
  wave: 51
  files: [grafana-datasource-loki-legacy.yaml, grafana-datasource-tempo-legacy.yaml]
# Needs the operator's CRD and webhook
instrumentation:
  app: instrumentation
  wave: 62
  files: [instrumentation.yaml]
{{- end -}}

{{/* Tenants that opt in to ECS log rules, with the sorted union of their ECS receivers' environments and service names. Scope: root. */}}
{{- define "lgtm-stack.ecsLogRuleTenants" -}}
{{- $out := list -}}
{{- range $tenant := .Values.tenants -}}
{{- if eq (dig "logRules" "ecs" "enabled" false $tenant) true -}}
{{- $environments := list -}}
{{- $services := list -}}
{{- range $receiver := ($tenant.receivers | default list) -}}
{{- if eq (get $receiver "mode") "ecs" -}}
{{- $environments = append $environments $receiver.environment -}}
{{- $services = concat $services $receiver.ecs.serviceNames -}}
{{- end -}}
{{- end -}}
{{- $out = append $out (dict "id" $tenant.id "environments" (uniq $environments | sortAlpha) "services" (uniq $services | sortAlpha)) -}}
{{- end -}}
{{- end -}}
{{- toYaml $out -}}
{{- end -}}

{{/* Ids of tenants whose namespaced log rule path is active: namespaces set, and the global knob on or the tenant opted in via logRules.namespaced. Scope: root. */}}
{{- define "lgtm-stack.namespacedLogRuleTenants" -}}
{{- $global := dig "namespacedTenants" true .Values.logRules -}}
{{- $out := list -}}
{{- range $tenant := .Values.tenants -}}
{{- $rules := dict -}}
{{- if kindIs "map" (get $tenant "logRules") -}}{{ $rules = $tenant.logRules }}{{- end -}}
{{- if and $tenant.namespaces (or (eq $global true) (eq (toString (dig "namespaced" false $rules)) "true")) -}}
{{- $out = append $out $tenant.id -}}
{{- end -}}
{{- end -}}
{{- toYaml $out -}}
{{- end -}}

{{/* Fail a log rule opt-in that cannot be honored safely. Scope: root. */}}
{{- define "lgtm-stack.validateEcsLogRules" -}}
{{- $namespacedOptIns := 0 -}}
{{- range $tenant := .Values.tenants -}}
{{- if kindIs "map" (get $tenant "logRules") -}}{{- if eq (toString (dig "namespaced" false $tenant.logRules)) "true" -}}{{ $namespacedOptIns = add1 $namespacedOptIns }}{{- end -}}{{- end -}}
{{- end -}}
{{- if hasKey .Values.logRules "namespacedTenants" -}}
{{- if not (kindIs "bool" .Values.logRules.namespacedTenants) -}}{{ fail "logRules.namespacedTenants must be a boolean" }}{{- end -}}
{{- if and (not .Values.logRules.namespacedTenants) (empty (include "lgtm-stack.ecsLogRuleTenants" . | fromYamlArray)) (eq $namespacedOptIns 0) -}}{{ fail "logRules.namespacedTenants false requires at least one tenant with logRules.ecs.enabled true or logRules.namespaced true" }}{{- end -}}
{{- end -}}
{{- range $tenant := .Values.tenants -}}
{{- if hasKey $tenant "logRules" -}}
{{- $rules := $tenant.logRules -}}
{{- if not (kindIs "map" $rules) -}}{{ fail (printf "tenant %s logRules must be an object" $tenant.id) }}{{- end -}}
{{- range $key, $_ := $rules -}}
{{- if and (ne $key "ecs") (ne $key "namespaced") -}}{{ fail (printf "tenant %s logRules has unknown key %s" $tenant.id $key) }}{{- end -}}
{{- end -}}
{{- if hasKey $rules "namespaced" -}}
{{- if not (kindIs "bool" $rules.namespaced) -}}{{ fail (printf "tenant %s logRules.namespaced must be a boolean" $tenant.id) }}{{- end -}}
{{- if $rules.namespaced -}}
{{- if not (eq $.Values.logRules.enabled true) -}}{{ fail (printf "tenant %s logRules.namespaced requires logRules.enabled true" $tenant.id) }}{{- end -}}
{{- if empty $tenant.namespaces -}}{{ fail (printf "tenant %s logRules.namespaced requires non-empty namespaces" $tenant.id) }}{{- end -}}
{{- if empty (get $tenant "ruleNamespaces") -}}{{ fail (printf "tenant %s logRules.namespaced requires an explicit non-empty ruleNamespaces" $tenant.id) }}{{- end -}}
{{- end -}}
{{- end -}}
{{- if hasKey $rules "ecs" -}}
{{- if not (kindIs "map" $rules.ecs) -}}{{ fail (printf "tenant %s logRules.ecs must be an object" $tenant.id) }}{{- end -}}
{{- range $key, $_ := $rules.ecs -}}
{{- if ne $key "enabled" -}}{{ fail (printf "tenant %s logRules.ecs has unknown key %s" $tenant.id $key) }}{{- end -}}
{{- end -}}
{{- if not (kindIs "bool" (dig "enabled" false $rules.ecs)) -}}{{ fail (printf "tenant %s logRules.ecs.enabled must be a boolean" $tenant.id) }}{{- end -}}
{{- if eq (dig "enabled" false $rules.ecs) true -}}
{{- if not (eq $.Values.logRules.enabled true) -}}{{ fail (printf "tenant %s logRules.ecs.enabled requires logRules.enabled true" $tenant.id) }}{{- end -}}
{{- if $tenant.namespaces -}}{{ fail (printf "tenant %s logRules.ecs.enabled cannot be combined with namespaces" $tenant.id) }}{{- end -}}
{{- if hasKey $tenant "ruleNamespaces" -}}{{ fail (printf "tenant %s logRules.ecs.enabled cannot be combined with ruleNamespaces" $tenant.id) }}{{- end -}}
{{- $ecsReceivers := 0 -}}
{{- range $receiver := ($tenant.receivers | default list) -}}
{{- if eq (get $receiver "mode") "ecs" -}}{{ $ecsReceivers = add1 $ecsReceivers }}{{- end -}}
{{- end -}}
{{- if eq $ecsReceivers 0 -}}{{ fail (printf "tenant %s logRules.ecs.enabled requires a receiver with mode ecs" $tenant.id) }}{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/* "true" when alerting.heartbeat.enabled is set; default off. Scope: root. */}}
{{- define "lgtm-stack.heartbeatEnabled" -}}
{{- $e := dig "heartbeat" "enabled" false .Values.alerting -}}
{{- if not (kindIs "bool" $e) -}}{{ fail "alerting.heartbeat.enabled must be a boolean" }}{{- end -}}
{{- if $e -}}true{{- end -}}
{{- end -}}

{{/* Watchdog heartbeat to SNS: reject an unusable configuration before it renders. A no-op while disabled. Scope: root. */}}
{{- define "lgtm-stack.validateHeartbeat" -}}
{{- if include "lgtm-stack.heartbeatEnabled" . -}}
{{- $hb := .Values.alerting.heartbeat -}}
{{- if not (eq (dig "slack" "enabled" false .Values.alerting) true) -}}{{ fail "alerting.heartbeat.enabled requires alerting.slack.enabled true: the Watchdog route must live in the global slack AlertmanagerConfig, a namespaced one would never match the cluster-wide Watchdog" }}{{- end -}}
{{- if not (eq .Values.components.kubePrometheusStack.enabled true) -}}{{ fail "alerting.heartbeat.enabled requires components.kubePrometheusStack.enabled true: nothing else carries the IRSA ServiceAccount annotation" }}{{- end -}}
{{- range $k := list "topicArn" "region" "roleArn" -}}
{{- if not (kindIs "string" (index $hb $k)) -}}{{ fail (printf "alerting.heartbeat.%s is required when alerting.heartbeat.enabled is true" $k) }}{{- end -}}
{{- if empty (index $hb $k) -}}{{ fail (printf "alerting.heartbeat.%s is required when alerting.heartbeat.enabled is true" $k) }}{{- end -}}
{{- end -}}
{{- if not (regexMatch "^[a-z]{2}(-[a-z]+)+-[0-9]+$" $hb.region) -}}{{ fail "alerting.heartbeat.region must be an AWS region such as eu-west-1" }}{{- end -}}
{{- if not (regexMatch "^arn:(aws|aws-cn|aws-us-gov):sns:[a-z]{2}(-[a-z]+)+-[0-9]+:[0-9]{12}:[A-Za-z0-9_-]{1,256}(\\.fifo)?$" $hb.topicArn) -}}{{ fail "alerting.heartbeat.topicArn must be an SNS topic ARN" }}{{- end -}}
{{- if not (regexMatch "^arn:(aws|aws-cn|aws-us-gov):iam::[0-9]{12}:role/[A-Za-z0-9+=,.@_/-]+$" $hb.roleArn) -}}{{ fail "alerting.heartbeat.roleArn must be an IAM role ARN" }}{{- end -}}
{{- $topic := splitList ":" $hb.topicArn -}}
{{- $role := splitList ":" $hb.roleArn -}}
{{- if ne (index $topic 3) $hb.region -}}{{ fail "alerting.heartbeat.region must equal the region of alerting.heartbeat.topicArn" }}{{- end -}}
{{- if ne (index $topic 1) (index $role 1) -}}{{ fail "alerting.heartbeat.topicArn and roleArn must be in the same AWS partition" }}{{- end -}}
{{- if ne (index $topic 4) (index $role 4) -}}{{ fail "alerting.heartbeat.topicArn and roleArn must belong to the same AWS account" }}{{- end -}}
{{- $interval := toString (dig "repeatInterval" "5m" $hb) -}}
{{- if or (not (regexMatch "^([0-9]+y)?([0-9]+w)?([0-9]+d)?([0-9]+h)?([0-9]+m)?([0-9]+s)?([0-9]+ms)?$" $interval)) (not (regexMatch "[1-9]" $interval)) -}}{{ fail "alerting.heartbeat.repeatInterval must be a positive duration such as 5m" }}{{- end -}}
{{- $sa := dig "alertmanager" "serviceAccount" dict .Values.components.kubePrometheusStack.values -}}
{{- if eq (dig "create" true $sa) false -}}{{ fail "alerting.heartbeat.enabled needs the Alertmanager ServiceAccount: components.kubePrometheusStack.values.alertmanager.serviceAccount.create must not be false" }}{{- end -}}
{{- $existing := dig "annotations" "eks.amazonaws.com/role-arn" "" $sa -}}
{{- if and $existing (ne (toString $existing) $hb.roleArn) -}}{{ fail "components.kubePrometheusStack.values.alertmanager.serviceAccount.annotations eks.amazonaws.com/role-arn conflicts with alerting.heartbeat.roleArn" }}{{- end -}}
{{- end -}}
{{- end -}}

{{/* Settings this chart derives from the top-level values, per component: (list $ key) */}}
{{- define "lgtm-stack.generated" -}}
{{- $ := index . 0 -}}
{{- $key := index . 1 -}}
{{- $v := $.Values -}}
{{- $mapping := include "lgtm-stack.orgMapping" $ -}}
{{- $flat := dig "flat" false $v.grafana.orgMapping -}}
{{- if and (eq $key "loki") $v.logRules.enabled }}
{{- $containers := list }}
{{- /* A missing canary ConfigMap must not keep the only Loki pod in ContainerCreating; LokiLogRulesNotLoaded covers it. */}}
{{- $volumes := list (dict "name" "rules-platform" "configMap" (dict "name" "loki-rules-platform" "optional" true)) }}
{{- $mounts := list (dict "name" "rules-platform" "mountPath" (printf "/rules/%s" $v.platformTenant) "readOnly" true) }}
{{- $overrides := dict }}
{{- $alertmanager := "http://kube-prometheus-stack-alertmanager.monitoring.svc.cluster.local:9093" }}
{{- $index := 0 }}
{{- /* Sidecars share the pod network, so the default health port 8080 collides for a second tenant. */}}
{{- $namespacedIds := include "lgtm-stack.namespacedLogRuleTenants" $ | fromYamlArray }}
{{- range $tenant := $v.tenants }}
{{- if has $tenant.id $namespacedIds }}
{{- $healthPort := add 8080 $index }}
{{- $volume := printf "rules-%d" $index }}
{{- $path := printf "/rules/%s" $tenant.id }}
{{- $ruleNamespaces := $tenant.namespaces }}
{{- if hasKey $tenant "ruleNamespaces" }}{{ $ruleNamespaces = $tenant.ruleNamespaces }}{{ end }}
{{- $volumes = append $volumes (dict "name" $volume "emptyDir" dict) }}
{{- $mounts = append $mounts (dict "name" $volume "mountPath" $path "readOnly" true) }}
{{- $env := list }}
{{- range $name, $value := dict "LABEL" "loki_rule" "FOLDER" $path "NAMESPACE" (join "," $ruleNamespaces) "RESOURCE" "configmap" "METHOD" "WATCH" "UNIQUE_FILENAMES" "true" "HEALTH_PORT" (toString $healthPort) "WATCH_SERVER_TIMEOUT" "60" "WATCH_CLIENT_TIMEOUT" "60" }}
{{- $env = append $env (dict "name" $name "value" $value) }}
{{- end }}
{{- $security := dict "readOnlyRootFilesystem" true "allowPrivilegeEscalation" false "capabilities" (dict "drop" (list "ALL")) "seccompProfile" (dict "type" "RuntimeDefault") }}
{{- /* Isolate writable volumes because k8s-sidecar-target-directory can override FOLDER. */}}
{{- $containers = append $containers (dict "name" (printf "rules-%s" $tenant.id) "image" $v.logRules.sidecar.image "env" $env "ports" (list (dict "name" (printf "http-rules-%d" $index) "containerPort" $healthPort)) "resources" $v.logRules.sidecar.resources "securityContext" $security "volumeMounts" (list (dict "name" $volume "mountPath" $path))) }}
{{- $index = int (add1 $index) }}
{{- /* Loki has no enforcedNamespaceLabel, so keep tenant namespaces to prevent routing forged alerts to the shared channel. */}}
{{- $relabels := list (dict "action" "keep" "source_labels" (list "namespace") "regex" (printf "^(%s)$" (join "|" $tenant.namespaces))) (dict "action" "replace" "target_label" "tenant" "replacement" $tenant.id) }}
{{- $_ := set $overrides $tenant.id (dict "ruler_max_rule_groups_per_tenant" $v.logRules.limits.maxRuleGroupsPerTenant "ruler_max_rules_per_rule_group" $v.logRules.limits.maxRulesPerRuleGroup "ruler_alertmanager_config" (dict "alertmanager_url" $alertmanager "enable_alertmanager_v2" true "alert_relabel_configs" $relabels)) }}
{{- end }}
{{- end }}
{{- /* ECS tenants have no Kubernetes namespace: mount a platform-owned ConfigMap straight at the tenant's rule path and relabel alerts to the tenant's declared ECS identity. */}}
{{- range $ecs := (include "lgtm-stack.ecsLogRuleTenants" $ | fromYamlArray) }}
{{- $volume := printf "rules-ecs-%s" $ecs.id }}
{{- $volumes = append $volumes (dict "name" $volume "configMap" (dict "name" (printf "loki-rules-ecs-%s" $ecs.id) "optional" true)) }}
{{- $mounts = append $mounts (dict "name" $volume "mountPath" (printf "/rules/%s" $ecs.id) "readOnly" true) }}
{{- $environments := list }}
{{- range $ecs.environments }}{{ $environments = append $environments (regexQuoteMeta .) }}{{ end }}
{{- $services := list }}
{{- range $ecs.services }}{{ $services = append $services (regexQuoteMeta .) }}{{ end }}
{{- /* No namespace label is ever admitted; env and service must match the tenant's ECS receivers; tenant is always overwritten. */}}
{{- $relabels := list (dict "action" "keep" "source_labels" (list "namespace") "regex" "^$") (dict "action" "keep" "source_labels" (list "env") "regex" (printf "^(%s)$" (join "|" $environments))) (dict "action" "keep" "source_labels" (list "service") "regex" (printf "^(%s)$" (join "|" $services))) (dict "action" "replace" "target_label" "tenant" "replacement" $ecs.id) }}
{{- $_ := set $overrides $ecs.id (dict "ruler_max_rule_groups_per_tenant" $v.logRules.limits.maxRuleGroupsPerTenant "ruler_max_rules_per_rule_group" $v.logRules.limits.maxRulesPerRuleGroup "ruler_alertmanager_config" (dict "alertmanager_url" $alertmanager "enable_alertmanager_v2" true "alert_relabel_configs" $relabels)) }}
{{- end }}
loki:
  rulerConfig:
    wal:
      dir: /var/loki/ruler-wal
    storage:
      type: local
      local:
        directory: /rules
    rule_path: /var/loki/rules-tmp
    alertmanager_url: {{ $alertmanager }}
    enable_alertmanager_v2: true
    enable_api: true
    ring:
      kvstore:
        store: inmemory
  runtimeConfig:
    overrides: {{ toYaml $overrides | nindent 6 }}
singleBinary:
  extraVolumes: {{ toYaml $volumes | nindent 4 }}
  extraVolumeMounts: {{ toYaml $mounts | nindent 4 }}
  extraContainers: {{ toYaml $containers | nindent 4 }}
{{- else if eq $key "kubePrometheusStack" }}
{{- with (include "lgtm-stack.daemonSetTolerations" $ | fromYamlArray) }}
prometheus-node-exporter:
  tolerations: {{- toYaml . | nindent 4 }}
{{- end }}
prometheus:
  prometheusSpec:
    externalLabels:
      cluster: {{ $v.cluster.name | quote }}
alertmanager:
  alertmanagerSpec:
    alertmanagerConfigMatcherStrategy:
      type: OnNamespace
{{- if $v.alerting.slack.enabled }}
    # The platform route must receive alerts from every namespace.
    alertmanagerConfiguration:
      name: slack
{{- end }}
{{- if include "lgtm-stack.heartbeatEnabled" $ }}
  # IRSA: the pod's web identity supplies the SNS credentials; the receiver sets only the region
  serviceAccount:
    annotations:
      eks.amazonaws.com/role-arn: {{ $v.alerting.heartbeat.roleArn | quote }}
{{- end }}
{{- else if eq $key "grafana" }}
{{- if include "lgtm-stack.hasTenantDashboards" $ }}
{{- $platform := $v.grafana.tenantDashboards.platformNamespaces }}
{{- if empty $platform }}{{ fail "grafana.tenantDashboards.platformNamespaces must not be empty" }}{{ end }}
{{- range $key := list "extraContainers" "extraVolumes" "extraVolumeMounts" "extraObjects" }}
{{- if hasKey $v.components.grafana.values $key }}{{ fail (printf "grafana.tenantDashboards cannot be combined with components.grafana.values.%s" $key) }}{{ end }}
{{- end }}
{{- if hasKey (dig "sidecar" "dashboards" dict $v.components.grafana.values) "searchNamespace" }}{{ fail "grafana.tenantDashboards cannot be combined with components.grafana.values.sidecar.dashboards.searchNamespace" }}{{ end }}
{{- if hasKey (dig "dashboardProviders" dict $v.components.grafana.values) "tenant-dashboardproviders.yaml" }}{{ fail "grafana.tenantDashboards cannot be combined with components.grafana.values.dashboardProviders.tenant-dashboardproviders.yaml" }}{{ end }}
{{- range $platform }}
{{- if eq (upper (toString .)) "ALL" }}{{ fail "grafana.tenantDashboards.platformNamespaces must not contain ALL" }}{{ end }}
{{- if or (not (kindIs "string" .)) (not (regexMatch "^[a-z0-9]([a-z0-9-]*[a-z0-9])?$" (toString .))) (gt (len (toString .)) 63) }}{{ fail "grafana.tenantDashboards.platformNamespaces must contain DNS-1123 labels" }}{{ end }}
{{- end }}
{{- $namespaces := dict }}
{{- $orgIds := dict }}
{{- $volumeNames := dict "sc-dashboard" true "sc-dashboard-volume" true }}
{{- $providerNames := dict (dig "sidecar" "dashboards" "provider" "name" "sidecarProvider" $v.components.grafana.values) true }}
{{- range $providerFile := (dig "dashboardProviders" dict $v.components.grafana.values) }}
{{- range $providerFile.providers }}
{{- $_ := set $providerNames .name true }}
{{- end }}
{{- end }}
{{- range $providerFile := (dig "dashboardProviders" dict $v.components.grafana.values) }}
{{- range $providerFile.providers }}
{{- if hasPrefix "/var/lib/grafana-tenant-dashboards" (toString (dig "options" "path" "" .)) }}{{ fail "components.grafana.values.dashboardProviders must not read /var/lib/grafana-tenant-dashboards; that path belongs to tenant dashboards" }}{{ end }}
{{- end }}
{{- end }}
{{- $healthPort := 8085 }}
{{- $volumes := list }}
{{- $mounts := list }}
{{- $containers := list }}
{{- $providers := list }}
{{- $objects := list }}
{{- $mountPaths := dict }}
{{- range $tenant := $v.tenants }}
{{- if has $tenant.id (list "general" "volume") }}{{ fail "tenant dashboard id must not be general or volume" }}{{ end }}
{{- range $tenant.namespaces }}
{{- if eq (upper (toString .)) "ALL" }}{{ fail "tenants[].namespaces must not contain ALL" }}{{ end }}
{{- if or (not (kindIs "string" .)) (not (regexMatch "^[a-z0-9]([a-z0-9-]*[a-z0-9])?$" (toString .))) (gt (len (toString .)) 63) }}{{ fail "tenants[].namespaces must contain DNS-1123 labels" }}{{ end }}
{{- if and (hasKey $namespaces .) (ne (index $namespaces .) $tenant.id) }}{{ fail "tenants[].namespaces must be unique across tenants" }}{{ end }}
{{- $_ := set $namespaces . $tenant.id }}
{{- if has . $platform }}{{ fail "tenant namespace must not be in grafana.tenantDashboards.platformNamespaces" }}{{ end }}
{{- end }}
{{- with $tenant.grafana }}
{{- if hasKey . "orgId" }}
{{- if or (kindIs "string" .orgId) (not (regexMatch "^[1-9][0-9]*$" (toString .orgId))) }}{{ fail "tenants[].grafana.orgId must be a positive integer" }}{{ end }}
{{- if eq (toString .orgId) "1" }}{{ fail "tenants[].grafana.orgId must not be 1" }}{{ end }}
{{- if hasKey $orgIds (toString .orgId) }}{{ fail "tenants[].grafana.orgId must be unique across tenants" }}{{ end }}
{{- $_ := set $orgIds (toString .orgId) true }}
{{- $ecs := include "lgtm-stack.ecsDashboards" $tenant }}
{{- if and (empty $tenant.namespaces) (not $ecs) }}{{ fail "tenants[].namespaces must be set when tenants[].grafana.orgId is set; an empty sidecar NAMESPACE watches the Grafana namespace" }}{{ end }}
{{- $id := $tenant.id }}
{{- $volume := printf "tenant-dash-%s" $id }}
{{- $home := printf "tenant-home-%s" $id }}
{{- range $name := ternary (list $volume) (list $volume $home) $flat }}
{{- if or (hasKey $volumeNames $name) (gt (len $name) 63) }}{{ fail "tenant dashboard volume names must be unique and at most 63 characters" }}{{ end }}
{{- $_ := set $volumeNames $name true }}
{{- end }}
{{- range $name := ternary (list (printf "tenant-%s" $id)) (list (printf "tenant-%s" $id) (printf "home-%s" $id)) $flat }}
{{- if hasKey $providerNames $name }}{{ fail "tenant dashboard provider names must be unique" }}{{ end }}
{{- $_ := set $providerNames $name true }}
{{- end }}
{{- $path := include "lgtm-stack.ecsDashboardsPath" $id }}
{{- $homePath := printf "/etc/grafana/tenant-home/%s" $id }}
{{- if $ecs }}
{{- /* An unlabelled ConfigMap (the sidecar never sees it), optional so a missing one leaves the pod running. */}}
{{- $volumes = append $volumes (dict "name" $volume "configMap" (dict "name" (printf "grafana-ecs-dashboards-%s" $id) "optional" true)) }}
{{- else }}
{{- $volumes = append $volumes (dict "name" $volume "emptyDir" dict) }}
{{- end }}
{{- if not $flat }}
{{- $volumes = append $volumes (dict "name" $home "configMap" (dict "name" (printf "grafana-tenant-home-%s" $id))) }}
{{- end }}
{{- $mounts = append $mounts (dict "name" $volume "mountPath" $path "readOnly" true) }}
{{- $_ := set $mountPaths $volume $path }}
{{- if not $flat }}
{{- $mounts = append $mounts (dict "name" $home "mountPath" $homePath "readOnly" true) }}
{{- end }}
{{- if not $ecs }}
{{- $env := list }}
{{- $env = append $env (dict "name" "HEALTH_PORT" "value" (toString $healthPort)) }}
{{- $healthPort = add1 $healthPort }}
{{- range $name, $value := dict "METHOD" "WATCH" "LABEL" "grafana_dashboard" "LABEL_VALUE" "1" "NAMESPACE" (join "," $tenant.namespaces) "RESOURCE" "configmap" "FOLDER" $path "UNIQUE_FILENAMES" "true" }}
{{- $env = append $env (dict "name" $name "value" $value) }}
{{- end }}
{{- $security := dict "readOnlyRootFilesystem" true "allowPrivilegeEscalation" false "capabilities" (dict "drop" (list "ALL")) "seccompProfile" (dict "type" "RuntimeDefault") }}
{{- $containers = append $containers (dict "name" (printf "grafana-sc-dashboard-%s" $id) "image" "quay.io/kiwigrid/k8s-sidecar:2.11.2" "env" $env "securityContext" $security "volumeMounts" (list (dict "name" $volume "mountPath" $path "readOnly" false))) }}
{{- end }}
{{- $providerIndex := len $providers }}
{{- if $flat }}
{{- $providers = append $providers (dict "name" (printf "tenant-%s" $id) "orgId" $tenant.grafana.orgId "folder" "" "type" "file" "updateIntervalSeconds" 30 "allowUiUpdates" false "disableDeletion" false "options" (dict "path" $path "foldersFromFilesStructure" false)) }}
{{- else }}
{{- range $isHome := list false true }}
{{- $providers = append $providers (dict "name" (printf "%s-%s" (ternary "home" "tenant" $isHome) $id) "orgId" $tenant.grafana.orgId "folder" $id "folderUid" $id "type" "file" "updateIntervalSeconds" 30 "allowUiUpdates" false "disableDeletion" $isHome "options" (dict "path" (ternary $homePath $path $isHome) "foldersFromFilesStructure" false)) }}
{{- end }}
{{- end }}
{{- if ne (index (index $providers $providerIndex).options "path") (index $mountPaths $volume) }}{{ fail "tenant dashboard provider path must equal its volume mount path" }}{{ end }}
{{- if not $flat }}
{{- $dashboard := dict "uid" (printf "%s-home" $id) "title" (printf "%s home" $id) "schemaVersion" 39 "panels" (list (dict "id" 1 "type" "text" "title" "Your dashboards" "gridPos" (dict "h" 6 "w" 24 "x" 0 "y" 0) "options" (dict "mode" "markdown" "content" (printf "Save dashboards and sub-folders inside the %s folder. Copy Git-managed dashboards to edit them." $id)))) }}
{{- $objects = append $objects (dict "apiVersion" "v1" "kind" "ConfigMap" "metadata" (dict "name" (printf "grafana-tenant-home-%s" $id) "namespace" $v.namespace) "data" (dict (printf "%s-home.json" $id) (toJson $dashboard))) }}
{{- end }}
{{- end }}
{{- end }}
{{- end }}
sidecar:
  dashboards:
    searchNamespace: {{ toYaml $platform | nindent 6 }}
{{- if $volumes }}
extraVolumes: {{ toYaml $volumes | nindent 2 }}
extraVolumeMounts: {{ toYaml $mounts | nindent 2 }}
{{- /* Only sidecar tenants run a container; a chart given extraContainers: "[]" would still render a sidecar list. */}}
{{- if $containers }}
extraContainers: {{ toYaml $containers | quote }}
{{- end }}
dashboardProviders:
  tenant-dashboardproviders.yaml:
    apiVersion: 1
    providers: {{ toYaml $providers | nindent 6 }}
extraObjects: {{ toYaml $objects | nindent 2 }}
{{- end }}
{{- end }}
{{- $orgMapping := list }}
{{- if $mapping }}
{{- if ne $v.grafana.sso.provider "keycloak" }}{{ fail "grafana.orgMapping requires grafana.sso.provider keycloak" }}{{ end }}
{{- $admins := $v.grafana.sso.keycloak.admin | default list }}
{{- range $admins }}
{{- if or (not (kindIs "string" .)) (eq . "") }}{{ fail "grafana.sso.keycloak.admin group must not contain : , whitespace or braces" }}{{ end }}
{{- if regexMatch "[:,[:space:]{}]" . }}{{ fail "grafana.sso.keycloak.admin group must not contain : , whitespace or braces" }}{{ end }}
{{- $orgMapping = append $orgMapping (printf "%s:*:Admin" .) }}
{{- end }}
{{- range $tenant := $v.tenants }}
{{- with $tenant.grafana }}
{{- range $role := list "Viewer" "Editor" }}
{{- $groups := list }}
{{- if eq $role "Viewer" }}{{ $groups = $tenant.grafana.viewers | default list }}{{ else }}{{ $groups = $tenant.grafana.editors | default list }}{{ end }}
{{- range $group := $groups }}
{{- if or (not (kindIs "string" $group)) (eq $group "") }}{{ fail "tenant grafana group must not be empty" }}{{ end }}
{{- if or (eq $group "sre") (has $group $admins) }}{{ fail "tenant grafana group must not be sre or an SSO admin group" }}{{ end }}
{{- if regexMatch "[:,[:space:]{}]" $group }}{{ fail "tenant grafana group must not contain : , whitespace or braces" }}{{ end }}
{{- $orgMapping = append $orgMapping (printf "%s:%s:%s" $group $tenant.id (ternary $role "Viewer" $flat)) }}
{{- end }}
{{- end }}
{{- end }}
{{- end }}
{{- end }}
{{- if or $v.grafana.domain $mapping }}
grafana.ini:
{{- with $v.grafana.domain }}
  server:
    root_url: https://{{ . }}
{{- end }}
{{- if $mapping }}
  auth.generic_oauth:
    org_attribute_path: groups
    org_mapping: {{ join " " $orgMapping | quote }}
{{- end }}
{{- end }}
{{- if $v.grafana.ingress.enabled }}
ingress:
  enabled: true
  ingressClassName: {{ $v.grafana.ingress.className }}
  {{- with $v.grafana.ingress.annotations }}
  annotations: {{- toYaml . | nindent 4 }}
  {{- end }}
  hosts: [{{ required "grafana.domain is required with grafana.ingress.enabled" $v.grafana.domain | quote }}]
{{- end }}
{{- $p := $v.grafana.sso.provider }}
{{- if not (has $p (list "none" "keycloak" "github")) }}{{ fail "grafana.sso.provider must be none, keycloak or github" }}{{ end }}
{{- if eq $p "keycloak" }}
{{- $_ := required "grafana.sso.keycloak.url is required" $v.grafana.sso.keycloak.url }}
{{- $_ := required "grafana.sso.keycloak.realm is required" $v.grafana.sso.keycloak.realm }}
{{- else if eq $p "github" }}
{{- $_ := required "grafana.sso.github.organization is required" $v.grafana.sso.github.organization }}
{{- $_ := required "grafana.sso.github.clientId is required" $v.grafana.sso.github.clientId }}
{{- end }}
{{- if ne $p "none" }}
sso:
  {{ $p }}: {{- toYaml (index $v.grafana.sso $p) | nindent 4 }}
{{- end }}
{{- else if eq $key "opentelemetryOperator" }}
admissionWebhooks:
  # Render the webhook cert as a plain resource, not a pre-upgrade hook, so ArgoCD keeps the first one
  secretAnnotations:
    helm.sh/hook: null
    helm.sh/hook-delete-policy: null
{{- else if eq $key "alloyGateway" }}
{{- if include "lgtm-stack.edgeSet" $ }}
controller:
  # The pair keeps one replica per zone where it can and lets a node drain take only one replica at a time
  podDisruptionBudget:
    enabled: true
    maxUnavailable: 1
  topologySpreadConstraints:
    - maxSkew: 1
      topologyKey: topology.kubernetes.io/zone
      whenUnsatisfiable: ScheduleAnyway
      labelSelector:
        matchLabels:
          app.kubernetes.io/name: alloy
          app.kubernetes.io/instance: alloy-gateway
{{- end }}
{{- else if eq $key "alloy" }}
{{- with (include "lgtm-stack.daemonSetTolerations" $ | fromYamlArray) }}
controller:
  tolerations: {{- toYaml . | nindent 4 }}
{{- end }}
{{- if $v.placement.nodeSelector }}
service:
  # Clusters that pin the stack usually run Fargate too, and a Fargate pod has no Alloy on its node
  internalTrafficPolicy: Cluster
{{- end }}
{{- end }}
{{- end -}}

{{/* Placement for (list $ "placement"|"edgePlacement"): edgePlacement applies when it sets a nodeSelector or tolerations, else placement */}}
{{- define "lgtm-stack.effectivePlacement" -}}
{{- $ := index . 0 -}}
{{- $p := $.Values.placement -}}
{{- if and (eq (index . 1) "edgePlacement") (include "lgtm-stack.edgeSet" $) -}}
{{- $p = $.Values.edgePlacement -}}
{{- end -}}
{{- dict "nodeSelector" ($p.nodeSelector | default dict) "tolerations" ($p.tolerations | default list) | toYaml -}}
{{- end -}}

{{/* Non-empty when edgePlacement sets a nodeSelector or tolerations */}}
{{- define "lgtm-stack.edgeSet" -}}
{{- if or .Values.edgePlacement.nodeSelector .Values.edgePlacement.tolerations -}}true{{- end -}}
{{- end -}}

{{/* Tolerations for DaemonSets, which must also run on edge nodes: placement's plus edgePlacement's */}}
{{- define "lgtm-stack.daemonSetTolerations" -}}
{{- toJson (concat (.Values.placement.tolerations | default list) (.Values.edgePlacement.tolerations | default list)) -}}
{{- end -}}

{{/* Final Helm values for a component: presets, then placement, then generated settings, then components.<key>.values */}}
{{- define "lgtm-stack.values" -}}
{{- $ := index . 0 -}}
{{- $key := index . 1 -}}
{{- $c := index . 2 -}}
{{- $out := dict -}}
{{- $presets := $c.presets -}}
{{- if and (eq $key "grafana") (ne $.Values.grafana.sso.provider "none") -}}
{{- $presets = append $presets (printf "grafana-sso-%s.yaml" $.Values.grafana.sso.provider) -}}
{{- end -}}
{{- range $presets -}}
{{- $file := $.Files.Get (printf "presets/%s" .) -}}
{{- if and (eq $key "alloy") (eq . "alloy.yaml") -}}
{{- $excluded := $.Values.podLogs.excludeNamespaces -}}
{{- if not (kindIs "slice" $excluded) -}}
{{- fail "podLogs.excludeNamespaces must be a list" -}}
{{- end -}}
{{- $excludedSet := $.Values.podLogs.excludeNamespaceSet | default dict -}}
{{- if not (kindIs "map" $excludedSet) -}}
{{- fail "podLogs.excludeNamespaceSet must be a map" -}}
{{- end -}}
{{- range $namespace, $on := $excludedSet -}}
{{- if not (and (kindIs "bool" $on) $on) -}}
{{- fail "podLogs.excludeNamespaceSet values must be true" -}}
{{- end -}}
{{- if not (has $namespace $excluded) -}}{{- $excluded = append $excluded $namespace -}}{{- end -}}
{{- end -}}
{{- range $excluded -}}
{{- if not (kindIs "string" .) -}}
{{- fail "podLogs.excludeNamespaces entries must be valid namespace names" -}}
{{- end -}}
{{- if or (gt (len .) 63) (not (regexMatch "^[a-z0-9]([-a-z0-9]*[a-z0-9])?$" .)) -}}
{{- fail "podLogs.excludeNamespaces entries must be valid namespace names" -}}
{{- end -}}
{{- end -}}
{{- $rule := "" -}}
{{- if $excluded -}}
{{- $rule = printf "        rule {\n          source_labels = [\"__meta_kubernetes_namespace\"]\n          regex         = \"^(%s)$\"\n          action        = \"drop\"\n        }\n" (join "|" $excluded) -}}
{{- end -}}
{{- $file = replace "        __POD_LOGS_EXCLUDE_NAMESPACES__\n" $rule $file -}}
{{- end -}}
{{- if has . (list "alloy.yaml" "alloy-gateway.yaml") -}}
{{- $file = tpl $file $ -}}
{{- end -}}
{{- if not $file -}}{{- fail (printf "unknown preset %s" .) -}}{{- end -}}
{{- include "lgtm-stack.merge" (list $out (fromYaml $file)) -}}
{{- end -}}
{{- range $field, $paths := dict "placement" $c.placement "edgePlacement" $c.edgePlacement -}}
{{- $p := include "lgtm-stack.effectivePlacement" (list $ $field) | fromYaml -}}
{{- $placement := dict -}}
{{- with $p.nodeSelector -}}{{- $_ := set $placement "nodeSelector" . -}}{{- end -}}
{{- with $p.tolerations -}}{{- $_ := set $placement "tolerations" . -}}{{- end -}}
{{- if $placement -}}
{{- range $paths -}}
{{- include "lgtm-stack.merge" (list $out (fromYaml (include "lgtm-stack.atPath" (list . $placement)))) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- include "lgtm-stack.merge" (list $out (fromYaml (include "lgtm-stack.generated" (list $ $key)) | default dict)) -}}
{{- include "lgtm-stack.merge" (list $out (index $.Values.components $key).values) -}}
{{- if and (eq $key "loki") $.Values.logRetention.environments -}}
{{- if not (kindIs "map" $.Values.logRetention.environments) -}}{{ fail "logRetention.environments must be a map" }}{{- end -}}
{{- $structured := $out.loki.structuredConfig | default dict -}}
{{- if not (dig "compactor" "retention_enabled" $out.loki.compactor.retention_enabled $structured) -}}{{ fail "logRetention.environments requires compactor retention_enabled" }}{{- end -}}
{{- if or (hasKey $out.loki.limits_config "retention_stream") (hasKey (get $structured "limits_config" | default dict) "retention_stream") -}}{{ fail "logRetention.environments conflicts with retention_stream" }}{{- end -}}
{{- $streams := list -}}
{{- range $name, $period := $.Values.logRetention.environments -}}
{{- if not (regexMatch "^[a-z0-9-]+$" $name) -}}{{ fail "logRetention environment names must match ^[a-z0-9-]+$" }}{{- end -}}
{{- if not (kindIs "string" $period) -}}{{ fail "logRetention period must be a duration of at least 24h" }}{{- end -}}
{{- if not (regexMatch "^([0-9]+y)?([0-9]+w)?([0-9]+d)?([0-9]+h)?([0-9]+m)?([0-9]+s)?([0-9]+ms)?$" $period) -}}{{ fail "logRetention period must be a duration of at least 24h" }}{{- end -}}
{{- $seconds := 0.0 -}}
{{- range regexFindAll "[0-9]+(ms|s|m|h|d|w|y)" $period -1 -}}
{{- $unit := regexFind "[a-z]+$" . -}}
{{- $amount := float64 (regexFind "^[0-9]+" .) -}}
{{- $seconds = addf $seconds (mulf $amount (get (dict "ms" 0.001 "s" 1 "m" 60 "h" 3600 "d" 86400 "w" 604800 "y" 31536000) $unit)) -}}
{{- end -}}
{{- if or (lt $seconds 86400.0) (gt $seconds 9223372036.854) -}}{{ fail "logRetention period must be a duration of at least 24h" }}{{- end -}}
{{- range $label := list "deployment_environment_name" "deployment_environment" -}}
{{- $streams = append $streams (dict "selector" (printf "{%s=%s}" $label ($name | quote)) "period" $period "priority" 1) -}}
{{- end -}}
{{- end -}}
{{- $_ := set $out.loki.limits_config "retention_stream" $streams -}}
{{- end -}}
{{- if eq $key "kubePrometheusStack" -}}
{{- $tenantRules := list -}}
{{- range $.Values.tenants -}}
{{- if .namespaces -}}
{{- $tenantRules = append $tenantRules (dict "action" "replace" "sourceLabels" (list "namespace") "regex" (printf "^(%s)$" (join "|" .namespaces)) "targetLabel" "tenant" "replacement" .id) -}}
{{- end -}}
{{- end -}}
{{- if $tenantRules -}}
{{/* Tenant rulers need namespace series stamped before consumer filters, without losing consumer relabel lists to merge replacement. */}}
{{- range $path := list "kube-state-metrics.prometheus.monitor.metricRelabelings" "kubelet.serviceMonitor.metricRelabelings" "kubelet.serviceMonitor.cAdvisorMetricRelabelings" -}}
{{- $parent := $out -}}
{{- $parts := splitList "." $path -}}
{{- range initial $parts -}}
{{- if not (index $parent .) -}}{{- $_ := set $parent . (dict) -}}{{- end -}}
{{- $parent = index $parent . -}}
{{- end -}}
{{- $leaf := last $parts -}}
{{- $_ := set $parent $leaf (concat $tenantRules (index $parent $leaf | default list)) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- toYaml $out -}}
{{- end -}}

{{/* Fields every Application shares: (list $ appName wave) */}}
{{- define "lgtm-stack.applicationHeader" -}}
{{- $ := index . 0 -}}
{{- $annotations := dict "argocd.argoproj.io/sync-wave" (index . 2) -}}
{{- if gt (len .) 3 -}}
{{- $_ := mergeOverwrite $annotations (index . 3 | default dict) -}}
{{- end -}}
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: {{ printf "%s%s" $.Values.argocd.namePrefix (index . 1) }}
  namespace: {{ $.Values.argocd.namespace }}
  annotations:
    argocd.argoproj.io/sync-wave: {{ index $annotations "argocd.argoproj.io/sync-wave" | quote }}
    {{- range $key, $value := omit $annotations "argocd.argoproj.io/sync-wave" }}
    {{ $key }}: {{ $value | quote }}
    {{- end }}
  finalizers:
    - resources-finalizer.argocd.argoproj.io
{{- end -}}

{{- define "lgtm-stack.destination" -}}
{{- $d := .Values.argocd.destination -}}
{{- if not (or $d.name $d.server) -}}{{- fail "argocd.destination.name or argocd.destination.server is required" -}}{{- end -}}
destination:
  {{- with $d.name }}
  name: {{ . }}
  {{- end }}
  {{- with $d.server }}
  server: {{ . }}
  {{- end }}
  namespace: {{ .Values.namespace }}
{{- end -}}

{{/* syncPolicy and revisionHistoryLimit, with RespectIgnoreDifferences added when the Application ignores diffs: (list $ hasIgnores) */}}
{{- define "lgtm-stack.syncPolicy" -}}
{{- $policy := deepCopy (index . 0).Values.argocd.syncPolicy -}}
{{- if index . 1 -}}
{{- $_ := set $policy "syncOptions" (append ($policy.syncOptions | default list) "RespectIgnoreDifferences=true") -}}
{{- end -}}
syncPolicy: {{- toYaml $policy | nindent 2 }}
{{- with (index . 0).Values.argocd.revisionHistoryLimit }}
revisionHistoryLimit: {{ . }}
{{- end }}
{{- end -}}
