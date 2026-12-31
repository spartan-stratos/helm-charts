# spartan-alerts chart

Provide namespace-scoped alert routing with optional webhook secret synchronization and consumer-supplied rule groups.

## Introduction

This chart creates one AlertmanagerConfig object that matches the namespace label. The operator's OnNamespace matcher strategy scopes every route to the release namespace.
Both route warning and critical alerts to Slack. Metric rules come from consumer-supplied `groups` or the opt-in catalogue. The log catalogue renders by default.

## Prerequisites

- Helm 3.x or later
- Prometheus Operator with AlertmanagerConfig and PrometheusRule CRDs and selectors that discover these objects
- External Secrets Operator with the external-secrets.io/v1 CRDs when secret synchronization is enabled
- A Slack webhook Secret with key `webhook-url`, or access to a webhook stored in AWS Secrets Manager

## Installing the Chart

```sh
helm install alerts ./charts/spartan-alerts -n notifications --create-namespace -f values.yaml
```

All objects use the release namespace. Without external secret synchronization, create the webhook Secret there before sending alerts.

Use `slack.enabled: false` only when a central route already delivers this namespace; otherwise its alerts have no route of their own. `alerting.tierRoutes` and `slack.channel` have no effect then. A webhook Secret synchronized by this chart is removed.

## New tenant

Keep alert values in the workload repository. The platform supplies the service identity,
environment, namespace and webhook Secret references; values files contain no webhook values.

| File | Purpose |
| --- | --- |
| `helm/alerts/values.yaml` | Shared catalogue sources, workloads and overrides |
| `helm/alerts/values-dev.yaml`, `values-prod.yaml` | Environment overrides, merged after shared values |
| `tests/rules.test.yaml` | Optional consumer promtool tests |
| `.github/workflows/alerts.yml` | Pull-request validation using the reusable workflow |

Start with one Deployment in `helm/alerts/values.yaml`:

```yaml
grafanaOrgId: 2
service:
  name: api
catalogue:
  enabled: true
  workloads:
    - name: api
      container: api
      podRegex: '^api-[a-z0-9]{9,10}-[a-z0-9]{5}$'
```

Replace the container and Deployment names with actual rendered values. Match the whole pod name,
including the ReplicaSet hash and pod suffix. A broad `api-.*` also matches hook Jobs that reuse the
application container name. Check actual pod names; other controllers use different naming patterns.

For five Deployments, use this complete example instead:

```yaml
grafanaOrgId: 2
service:
  name: api
catalogue:
  enabled: true
  workloads:
    - name: api
      container: api
      podRegex: '^api-[a-z0-9]{9,10}-[a-z0-9]{5}$'
    - name: worker-a
      container: worker-a
      podRegex: '^worker-a-[a-z0-9]{9,10}-[a-z0-9]{5}$'
    - name: worker-b
      container: worker-b
      podRegex: '^worker-b-[a-z0-9]{9,10}-[a-z0-9]{5}$'
    - name: voice
      container: voice
      podRegex: '^voice-[a-z0-9]{9,10}-[a-z0-9]{5}$'
      overrides:
        NoReadyPods: {enabled: false}
    - name: bench
      container: bench
      podRegex: '^bench-[a-z0-9]{9,10}-[a-z0-9]{5}$'
      overrides:
        NoReadyPods: {enabled: false}
```

Here voice and bench may scale to zero (`minReplicas: 0` in their workload configuration).
Disable `NoReadyPods` only for those workloads; keep it for always-on workloads.
The chart does not read replica settings. This rule checks Ready condition, including Running but
unready pods. It also fires when workload readiness series are absent but the namespace has current
pod-phase metrics and readiness metrics seen within the last day, including when every pod is
unschedulable. Without that evidence, it stays silent.

Put environment differences in `helm/alerts/values-dev.yaml`, for example:

```yaml
env: dev
catalogue:
  overrides:
    HttpP95Slow: {threshold: 2}
```

Create the prod file with its intended overrides. Keep `http` on and set `otelJvm` and `otelDbPool`
to `true` from the start: they stay silent until their series exist. Enable the other opt-in sources
after their required series are visible; see [New Source Prerequisites](#new-source-prerequisites).
Request this platform registry fragment under the tenant environment's `lgtm.alerts` block:

```json
{
  "lgtm": {
    "alerts": {
      "chart_version": "0.6.3",
      "values_revision": "main"
    }
  }
}
```

This is registry configuration, not Helm values. Select a published chart version and the workload
repository's `master`, `main` or `v*` release revision. The platform supplies repository wiring,
values paths and webhook Secret references. Registration alone does not prove alert delivery.

Validate both merged environments on pull requests. Replace both SHA placeholders with the same
full chart release commit SHA and replace the namespaces with the real release namespaces:

```yaml
name: Alert rules
on: pull_request
jobs:
  alerts:
    strategy:
      matrix:
        env: [dev, prod]
    permissions:
      contents: read
    uses: spartan-stratos/helm-charts/.github/workflows/_spartan-alerts-check.yml@<40-char-sha>
    with:
      helm-charts-ref: <40-char-sha>
      values-files: |
        helm/alerts/values.yaml
        helm/alerts/values-${{ matrix.env }}.yaml
      namespace: example-${{ matrix.env }}
      service-names: api
```

Add `tests-file: tests/rules.test.yaml` only when that file exists. The workflow renders the pinned
chart, checks selector scope and validates merged rules with promtool. After deployment, verify
tenant-visible series and a sanctioned alert's actual delivery to the intended channel.

## Configuration

| Key | Default | Description |
| --- | --- | --- |
| `service` | `{name: service, short: ""}` | Alert identity settings. |
| `service.name` | `service` | Service matcher, rule resource name, and metric selector identity. |
| `service.short` | `""` | Explicit short name wins; otherwise use `service.name` with a leading `service-` removed. |
| `env` | `""` | Environment suffix in receiver names. |
| `workloadCluster` | `""` | Cluster name displayed in Slack messages. |
| `grafanaUrl` | `""` | Base URL for alert and dashboard links. |
| `grafanaOrgId` | *(required)* | Required positive Grafana organization ID for Slack evidence links. Unset or empty values fail rendering. Enables Explore logs and error trace links for the first three alerts; pod alerts link only to logs. Service log links select `service_name` and filter structured `k8s_namespace_name` metadata to the release namespace without requiring a `service_namespace` stream label. Pod log queries are unchanged. The user's org role must allow Explore access. |
| `grafanaPlatformLogsOrgId` | `""` | Positive Grafana organization ID that holds the namespace's container stdout logs. When set, Logs links (including a title link that opens logs) use it and query `{namespace="<release namespace>"}`, plus `\| pod="<pod>"` for pod alerts. Trace links stay on `grafanaOrgId`, which is required. The user needs Explore access in this organization. |
| `nameSuffix` | `""` | Optional suffix appended with a hyphen to both AlertmanagerConfig names and the PrometheusRule name. Empty preserves existing names. |
| `routeMatchers` | `[]` | Additional `{name, value, matchType}` matchers appended to both routes. `matchType` is optional and omitted when empty. |
| `slack` | `{secretName: alert-slack, channel: ""}` | Webhook and channel settings. |
| `slack.secretName` | `alert-slack` | Webhook Secret name; also names the optional ExternalSecret and SecretStore. |
| `slack.enabled` | `true` | Enable this namespace's Slack route and webhook secret synchronization. |
| `slack.channel` | `""` | Channel name; a leading `#` is optional. Empty omits the channel override. |
| `externalSecrets` | `{enabled: false, secretArn: "", region: "", serviceAccount: alert-secrets, roleArn: ""}` | Optional webhook secret synchronization settings. |
| `externalSecrets.enabled` | `false` | Create an ExternalSecret, SecretStore, and ServiceAccount; requires `slack.enabled`. |
| `externalSecrets.secretArn` | `""` | Secrets Manager secret ARN containing the webhook URL; required when enabled. |
| `externalSecrets.region` | `""` | Secrets Manager region; required when enabled. |
| `externalSecrets.serviceAccount` | `alert-secrets` | ServiceAccount used by the SecretStore for JWT authentication. |
| `externalSecrets.roleArn` | `""` | IAM role ARN annotated on the ServiceAccount; required when enabled. |
| `alerting.tierRoutes` | `{}` | Per-tier repeat intervals, for example `{P1: {repeatInterval: 1h}, P2: {repeatInterval: 1h}}`. Keys are P1, P2 or P3; `repeatInterval` is required and looks like `1h` or `30m`. Empty renders nothing extra. |
| `groups` | `[]` | PrometheusRule groups rendered in order with supported tokens expanded. Empty renders no PrometheusRule. |
| `disabledGroupAlerts` | `{}` | Alerts under `groups` to leave out, as a map of alert name to reason. See [Turn off one alert per environment](#turn-off-one-alert-per-environment). |
| `httpLatency.selector` | `""` | Metric selector for the route latency alerts. Empty uses `catalogue.httpSelector`, then the release namespace and `service.name`. |
| `httpLatency.excludeRoutes` | `[]` | Route regexes that the remainder tier also leaves out. |
| `httpLatency.tiers` | `{}` | Route latency alerts keyed by alert name. Empty renders nothing. See [Route latency alerts](#route-latency-alerts). |
| `logCatalogue.enabled` | `true` | Render one Loki rule ConfigMap in the release namespace. Set false to opt out. |
| `logCatalogue.selector` | `{service_name=~".+"}` | LogQL stream selector. Supports group tokens; every query also filters structured `k8s_namespace_name` to the release namespace. |
| `logCatalogue.oomPattern` | `\b(OutOfMemoryError\|StackOverflowError)` | Memory exhaustion line regex. The word boundary skips JVM flag names such as `HeapDumpOnOutOfMemoryError`. |
| `logCatalogue.errorPattern` | `(?i)(\bERROR\b\|\bFATAL\b\|Exception)` | Error line regex. |
| `logCatalogue.errorMatch` | `text` | `text` counts lines that match `errorPattern`. `level` counts lines whose `detected_level` matches `errorLevels`, so a handled error logged as a warning does not count. |
| `logCatalogue.errorLevels` | `error\|fatal\|critical` | Level regex used when `errorMatch` is `level`. |
| `logCatalogue.errorBurstThreshold` | `200` | Error lines per 10m, sustained for 10m. |
| `logCatalogue.volume.warnBytes` | `100000000` | Hourly bytes warning, sustained for 15m. Decimal MB. |
| `logCatalogue.volume.critBytes` | `500000000` | Hourly bytes critical, sustained for 15m. Must exceed warnBytes. |
| `logCatalogue.volume.spikeFactor` | `5` | Multiplier of the same hour yesterday, sustained for 30m. |
| `logCatalogue.volume.spikeFloorBytes` | `25000000` | Current hourly bytes must also exceed this floor for a spike. |
| `logCatalogue.overrides` | `{}` | Base names LogOutOfMemory, LogErrorBurst, LogVolumeHigh, LogVolumeSpike accept enabled and tier P1/P2/P3. LogVolumeHigh controls both severities. |

The log catalogue uses `catalogue.alertPrefix` and `catalogue.runbookUrl`. Its group is `<alertPrefix>-log-<env>`.
Log alerts that match a pattern carry `explore_log_filter`, and their Logs link filters on it. With `errorMatch: level` the error burst carries `explore_log_level` instead.
Generated log catalogue and log volume alerts carry `explore_log_selector` so their Logs links use that annotation verbatim unless a pod label is present. Catalogue annotations include the release namespace filter; log volume annotations keep the expanded configured selector without adding a namespace filter.
The default stream selector relies on Loki tenant isolation through `X-Scope-OrgID`; it does not pin tenant-specific service names.
Only logs carrying the release namespace as structured `k8s_namespace_name` match. Missing metadata leaves these rules silent.
The platform must watch the release namespace and load the ConfigMap into the correct tenant.
Custom log rules with a rendered catalogue alert name fail rendering unless that catalogue alert is disabled.
No previous-day series means the spike comparison stays silent; the absolute volume rules still apply.

Validate log rules with `helm unittest charts/spartan-alerts` and `bash charts/spartan-alerts/files/tests/test-log-catalogue.sh`.
Add `--runtime` to run the pinned Loki load, evaluation and isolation checks and volume expression fire/quiet checks using Docker.
The volume checks use small byte thresholds and assert query results; they do not wait through the 15m alert pending period.

The chart's namespace route matches on a static `namespace` label, so every alerting rule needs one.
For each rule with an `alert` key and no `namespace` label, the chart sets it to the release namespace; an explicit value is kept.
Recording rules do not receive a namespace label. Rule content is never passed through Helm templating, so `{{ $labels.x }}` stays literal.
Keep metric selectors scoped to the intended workload when sharing Prometheus.
A rule with a `severity` label and no `tier` label gets one: critical is P2, anything else is P3. An explicit `tier` is kept.

### Priority tiers

The Slack title shows the tier after the status, for example `[FIRING:1] [P2] ApiDown (critical)`. An alert without a `tier` label keeps the old title.
All tiers post to the same channel. Every tier repeats every 4h unless `alerting.tierRoutes` sets its own interval.
Each configured tier adds one nested route under the top route of both AlertmanagerConfigs. It matches the `tier` label, uses the same receiver and does not continue, so an alert posts once.

### Platform values and group tokens

The platform passes `service.name`, `env`, `workloadCluster`, `slack.secretName`, `grafanaUrl` and `externalSecrets.*`.
The tenant's own values file sets `grafanaOrgId` to its positive Grafana organization ID.
`slack.secretName` still defaults to `alert-slack`; `grafanaUrl` still defaults to empty.
The same secret name is used by SecretStore, ExternalSecret and both Slack receivers.

Group names, rule expressions, label values and annotation values support these tokens:
`${SERVICE_NAME}`, `${SERVICE_SHORT}`, `${ENV}`, `${NAMESPACE}`, `${CLUSTER_NAME}`,
`${GRAFANA_URL}`, `${ALERT_SLACK_SECRET}`, `${ALERT_SLACK_CHANNEL}` and `${RUNBOOK_URL}`.
`${RUNBOOK_URL}` is `catalogue.runbookUrl`, so a rule can set `runbook_url: '${RUNBOOK_URL}#anchor'` and the base URL is set once.
Unknown uppercase tokens and used tokens with empty values fail rendering.
Only `${[A-Z][A-Z0-9_]*}` is a token; `${1}` in `label_replace` stays literal.

### Minimal Example

Use an existing Secret named `alert-slack` with key `webhook-url` in the release namespace:

```yaml
service:
  name: api
  short: api
env: dev
grafanaOrgId: 2
slack:
  secretName: alert-slack
```

No PrometheusRule or secret synchronization objects render by default. An empty channel uses the webhook's default destination.
Alertmanager message templates remain literal for Alertmanager to evaluate.

### Shared Namespace Example

Install dev and prod releases into the same `notifications` namespace with separate values files:

```yaml
# dev.yaml
env: dev
grafanaOrgId: 2
nameSuffix: dev
slack:
  secretName: alert-slack-dev
  channel: alerts-dev
externalSecrets:
  serviceAccount: alert-secrets-dev
routeMatchers:
  - name: env
    value: dev
---
# prod.yaml
env: prod
grafanaOrgId: 2
nameSuffix: prod
slack:
  secretName: alert-slack-prod
  channel: alerts-prod
externalSecrets:
  serviceAccount: alert-secrets-prod
routeMatchers:
  - name: env
    value: prod
```

```sh
helm install alerts-dev ./charts/spartan-alerts -n notifications -f dev.yaml
helm install alerts-prod ./charts/spartan-alerts -n notifications -f prod.yaml
```

Alerts must carry the matching `env` label; set it explicitly in each release's alert rule labels.
Create both webhook Secrets, or enable external secret synchronization with the required settings below for each release.

### Rule Groups Example

```yaml
groups:
  - name: api
    rules:
      - alert: ApiDown
        expr: up{job="api"} == 0
        for: 5m
        labels:
          severity: critical
        annotations:
          summary: "{{ $labels.pod }} is down"
```

### Turn Off One Alert per Environment

Helm replaces lists across values files, so a per-environment file cannot remove one entry of `groups`.
Name the alert in `disabledGroupAlerts` instead, with the reason:

```yaml
disabledGroupAlerts:
  ApiDown: the API does not run in dev
```

Every rule under `groups` with that alert name is left out, and a group left without rules is dropped.
A name that matches no alert, or a blank reason, fails rendering. Set the name to `null` in a later values file to turn the alert back on.
Recording rules are never removed. Use `catalogue.overrides` to turn off catalogue alerts.

### Loki Rule ConfigMaps

Set `logRules.configMaps` to deliver plain Loki rules through the existing platform alerts Application.
The default `[]` renders no ConfigMaps. Each item creates `<release name>-loki-rules-<name>` with label `loki_rule: "1"`
and one data key `<name>.yaml` containing the `groups` list. Rules retain literal tokens and template strings.

```yaml
logRules:
  configMaps:
    - name: api-errors
      namespace: tenant-prod
      groups:
        - name: api
          rules:
            - alert: ApiErrors
              expr: 'sum(count_over_time({service_name="api"} | k8s_namespace_name="tenant-prod" |= "error" [5m])) > 10'
              labels:
                namespace: tenant-prod
                severity: warning
```

Names must be unique DNS-1123 labels, at most 40 characters. Namespace defaults to the release namespace;
`monitoring` is forbidden, including as the default. This is an exception to the release-namespace rule above.
Each item needs a non-empty groups list; every group needs a name and non-empty rules list.
Unknown keys on `logRules` or an item fail rendering.
`logRules.configMaps[].groups` expands the same tokens as consumer `groups` in names, labels and expressions; unknown or empty tokens fail rendering and name the groups field.

ConfigMaps do nothing unless a Loki rules sidecar watches the target namespace.
The namespace label and pipeline filter inside the rules are the tenant's responsibility and are not validated here.
Removing an item prunes its ConfigMap when the Application prunes resources.

### External Secrets Example

Replace the ARN placeholders with your secret and a role permitted to read it. The secret value must contain the webhook URL.

```yaml
service:
  name: api
  short: api
env: dev
workloadCluster: workload-dev
grafanaUrl: https://grafana.example
grafanaOrgId: 2
slack:
  secretName: alert-slack
  channel: alerts
externalSecrets:
  enabled: true
  secretArn: <secret-arn>
  region: us-west-2
  serviceAccount: alert-secrets
  roleArn: <role-arn>
```

The ExternalSecret refreshes hourly and writes the `webhook-url` key to `slack.secretName`.
The role must trust the configured ServiceAccount in the release namespace through the cluster's IAM OIDC provider.

## Route latency alerts

`httpLatency.tiers` renders one PrometheusRule, `<service.name>[-nameSuffix]-latency`, with one p95 alert per tier.
It works with or without `catalogue.enabled`. A chart older than 0.16.0 ignores the `httpLatency` key without an error.

| Tier field | Default | Description |
| --- | --- | --- |
| `routes` | *(required)* | Non-empty list of regexes matched against `http_route`. |
| `threshold` | *(required)* | p95 limit in seconds, above 0. |
| `remainder` | `false` | Leave out the routes of every other tier and `httpLatency.excludeRoutes`. At most one tier. |
| `window` | `5m` | Rate window. |
| `for` | `10m` | How long the limit must be exceeded. |
| `severity` | `warning` | `warning` or `critical`. |
| `tier` | `P3` | `P1` to `P4`. |
| `summary`, `description` | name the route and threshold | Support group tokens and Prometheus templates. |

Shared values:

```yaml
service:
  name: example-api
httpLatency:
  excludeRoutes: ['/health']
  tiers:
    ApiLatencyHigh:
      routes: ['.*']
      remainder: true
      threshold: 1
    ReportLatencyHigh:
      routes: ['/reports/.*']
      threshold: 5
```

An environment file overrides one field and keeps the rest:

```yaml
httpLatency:
  tiers:
    ReportLatencyHigh:
      threshold: 8
```

Setting a tier to `null` removes it, and the remainder tier covers its routes again.
`nameSuffix: latency` is rejected when tiers are set.

## Alert Catalogue

Set `catalogue.enabled: true` to render a separate PrometheusRule named `<service.name>[-<nameSuffix>]-catalogue`.
The group name is `spartan-alerts-catalogue`. The value `nameSuffix: catalogue` is reserved when the catalogue is enabled.
Consumer `groups` remain independent.

### Catalogue Values

| Key under `catalogue` | Default | Description |
| --- | --- | --- |
| `enabled` | `false` | Render catalogue rules. |
| `alertPrefix` | `""` | Prepend to prefixable alert names only. |
| `container` | `""` | Required container name when kubeState or cadvisor is enabled and workloads is empty. |
| `podRegex` | `""` | Required pod name regex when kubeState or cadvisor is enabled and workloads is empty. |
| `workloads` | `[]` | List of `{name, container, podRegex, alertPrefix, overrides}`. See below. |
| `serviceName` | `""` | Durable metric `service_name` selector. Empty selects on the namespace alone; set it when several services in the namespace report durable metrics. Accepts `${NAMESPACE}`, `${SERVICE_NAME}` and `${ENV}`. |
| `migration.jobRegex` | `.*migrat.*` | Migration Job name regex. |
| `httpSelector` | `""` | Raw PromQL label matchers. Empty uses `namespace="<release namespace>",service_name="<service.name>"`. Accepts `${NAMESPACE}`, `${SERVICE_NAME}` and `${ENV}`. |
| `tagProject` | `""` | RDS and ElastiCache `tag_Project` selector. Empty uses `service.name`. Accepts `${NAMESPACE}`, `${SERVICE_NAME}` and `${ENV}`. |
| `runbookUrl` | `""` | Optional `runbook_url` annotation on every catalogue rule. Every rule also gets an `explore_expr` annotation (its expression) that feeds the Slack Metrics link. |
| `dashboards.pod` | `""` | Grafana path template (for example `/d/<uid>?var-namespace=${NAMESPACE}&var-pod={{ $labels.pod }}&orgId=1`) set as the `dashboard_url` annotation on pod-level rules (not NoReadyPods). Slack prefixes it with `grafanaUrl`. Accepts `${NAMESPACE}`, `${SERVICE_NAME}` and `${ENV}`; `{{ $labels.pod }}` stays a Prometheus template. |
| `sources` | `{kubeState: true, cadvisor: true, http: true, probe: true, rds: false, elasticache: false, durable: false, otelJvm: false, otelDbPool: false, migration: false, podsMissing: true, errorBudget: true, latencyBudget: false}` | Render a rule only when all its sources are enabled. `podsMissing` alerts when a workload has no Running pod at all; it needs `kube_namespace_status_phase` for the namespace, so a stopped kube-state-metrics does not page. `NoReadyPods` separately checks readiness and requires current pod-phase metrics and readiness metrics seen in the namespace within the last day when workload readiness series are absent. `errorBudget` adds fast and slow burn alerts for a 99.5% SLO on 5xx responses; turn one off through `overrides`. Opt-in `latencyBudget` adds fast and slow burns for a 99% under 1 second latency SLO. For `podsMissing`, `errorBudget` and `latencyBudget` only, an alert with the same final name under `groups` replaces the catalogue one. |
| `rds.storageWarningBytes` | `0` | Free storage warning threshold in bytes. Zero omits the rule. |
| `rds.storageCriticalBytes` | `0` | Free storage critical threshold in bytes. Zero omits the rule. |
| `inhibit` | `true` | Add critical-to-warning inhibition when the catalogue is enabled. |
| `overrides` | `{}` | Map base alert names to `threshold`, `for`, `severity`, `enabled`, `tier`, `runbookUrl`, or `dashboardUrl`. `runbookUrl` must start with `https://` and replaces the catalogue runbook for that rule. `dashboardUrl` must start with `/` and replaces the rule dashboard, including `dashboards.pod`; `${NAMESPACE}` expands in it. Slack prefixes the Grafana address. Workload overrides accept the same fields and take precedence. |

### catalogue.workloads

Use a workload list for separate container and pod selectors:

```yaml
catalogue:
  enabled: true
  workloads:
    - name: api
      container: api
      podRegex: 'api-[a-z0-9]{9,10}-[a-z0-9]{5}'
    - name: worker-general
      container: worker-general
      podRegex: 'worker-general-[a-z0-9]{9,10}-[a-z0-9]{5}'
    - name: worker-media
      container: worker-media
      podRegex: 'worker-media-[a-z0-9]{9,10}-[a-z0-9]{5}'
    - name: worker-voice
      container: worker-voice
      podRegex: 'worker-voice-[a-z0-9]{9,10}-[a-z0-9]{5}'
    - name: worker-bench
      container: worker-bench
      podRegex: 'worker-bench-[a-z0-9]{9,10}-[a-z0-9]{5}'
```

Each entry requires a unique name, container, and podRegex. Do not set scalar `container` or `podRegex` with this list.
The podRegex values must not overlap. They must exclude hook and Job pods, including migration Jobs.
The example matches Deployment pod names. Adapt it to your controller's naming pattern and check actual pod names.
Only the eight kubeState and cadvisor workload rules render per workload and gain a `workload` label. Other rules render once.
An optional workload `alertPrefix` replaces the catalogue prefix. Non-empty workload prefixes must be unique.
Workload `overrides` use the same fields as catalogue overrides and take precedence over them.
The same-severity guard applies within each workload and catalogue ID.

With a non-empty list, AlertmanagerConfig grouping and inhibition include `workload`, and Slack displays it when present.
With an empty list, scalar selectors and AlertmanagerConfig output retain 0.3.0 behavior.

### Catalogue Rules

This table is generated from `files/catalogue.yaml`. Thresholds are numeric values, with units in the adjacent column.
The tier follows the final severity: critical is P2 and warning is P3.

| Alert | Prefixable | Sources | Unit | Default threshold | For | Severity | Tier |
| --- | --- | --- | --- | --- | --- | --- | --- |
| DurableQueueNotDraining | false | durable | count | 0 | 30m | warning | P3 |
| DurableActivitiesNotRegistered | false | durable | count | 0 | 10m | critical | P2 |
| JvmHeapHigh | false | otelJvm | ratio | 0.9 | 15m | warning | P3 |
| DbPoolHigh | false | otelDbPool | ratio | 0.9 | 10m | warning | P3 |
| MigrationJobFailed | false | kubeState, migration | count | 0 | 5m | critical | P2 |
| ContainerRestarting | true | kubeState | count | 0 | 1m | critical | P2 |
| PodStuckWaiting | true | kubeState | count | 1 | 5m | critical | P2 |
| PodFailed | true | kubeState | count | 0 | 5m | critical | P2 |
| NoReadyPods | true | kubeState | count | 0 | 5m | critical | P2 |
| MemoryNearLimit | true | cadvisor | ratio | 0.8 | 5m | warning | P3 |
| CpuHigh | true | cadvisor, kubeState | ratio | 0.8 | 5m | warning | P3 |
| CpuThrottled | true | cadvisor | ratio | 0.25 | 15m | warning | P3 |
| OomKilled | true | cadvisor | count | 0 | 0m | warning | P3 |
| HttpP95Slow | true | http | seconds | 1 | 5m | warning | P3 |
| Http5xx | true | http | ratio | 0.05 | 5m | warning | P3 |
| ApiLatencyBudgetFastBurn | false | http, latencyBudget | ratio | 0.144 | 2m | critical | P2 |
| ApiLatencyBudgetSlowBurn | false | http, latencyBudget | ratio | 0.06 | 15m | warning | P3 |
| UptimeProbeFailed | true | probe | count | 0 | 2m | critical | P2 |
| RdsCpuHigh | false | rds | percent | 70 | 5m | warning | P3 |
| RdsCpuCritical | false | rds | percent | 80 | 5m | critical | P2 |
| RdsStorageLow | false | rds | bytes | 0 | 15m | warning | P3 |
| RdsStorageCritical | false | rds | bytes | 0 | 15m | critical | P2 |
| ElasticacheCpuHigh | false | elasticache | percent | 70 | 5m | warning | P3 |
| ElasticacheCpuCritical | false | elasticache | percent | 80 | 5m | critical | P2 |
| ElasticacheMemoryHigh | false | elasticache | percent | 70 | 5m | warning | P3 |
| ElasticacheMemoryCritical | false | elasticache | percent | 80 | 5m | critical | P2 |
| ElasticacheEvictions | false | elasticache | count | 0 | 0m | warning | P3 |

CpuHigh requires both cadvisor and kubeState. It cannot fire for a container without a positive CPU limit.
NoReadyPods checks Ready condition and fires even for Running but unready pods. Missing workload
readiness series count as zero only when the namespace has current pod-phase metrics and readiness
metrics seen within the last day; otherwise it stays silent, including when readiness metrics were never collected.
PodFailed excludes Evicted pods. Scope `podRegex` to app pods to exclude jobs.
HTTP rules assume stable OTel metric names `http_server_request_duration_seconds` and label `http_response_status_code`.
Http5xx also requires at least two errors in five minutes. It stays silent at zero traffic or a single error.
Its summary reports the error count in five minutes; the threshold remains a request ratio.

Enable `catalogue.sources.latencyBudget: true` with `catalogue.sources.http: true` for a latency SLO
of 99% of requests under 1 second. It requires the `le="1"` histogram bucket. Slow share is the
summed count increase minus the summed bucket increase, divided by the summed count increase.
Fast burn needs a share above 0.144 over both 1h and 5m and at least 5 slow requests in 1h,
held for 2m. Slow burn needs a share above 0.06 over both 6h and 30m and at least 10 slow
requests in 6h, held for 15m. Both stay silent when their short window has no traffic.
Routes matching `/health.*` are excluded. Requests without an `http_route` label, including
health checks, count as traffic and dilute the share when they complete within 1 second.
Both rules link to server traces longer than 1 second and yield to consumer rules with the same final name.

Probe rules select all `probe_success` series in the release namespace.
RDS and ElastiCache selectors exclude `name="global"` and match `tag_Project`.
Use one catalogue per tagProject to avoid duplicate cloud alerts.
Missing cloud exporter series leave these rules silent; they do not detect exporter absence.

### New Source Prerequisites

All four new sources default to false in the chart. Service repos should set `otelJvm` and
`otelDbPool` to `true` from the start, then confirm the series. Enable `durable` and `migration` only
after confirming theirs.
Replace `notifications` below with the release namespace.
Each query must return a positive count for every listed metric. Missing series leave alerts silent.

| Source | Required series and labels | PromQL count query |
| --- | --- | --- |
| `durable` | `durable_queue_depth` and `durable_runtime_registered_activities`, with `namespace`, plus `service_name` when `catalogue.serviceName` is set; queue depth also uses `queue_name`. | `count by (__name__) ({__name__=~"durable_queue_depth\|durable_runtime_registered_activities",namespace="notifications"})` |
| `otelJvm` | `jvm_memory_used_bytes` and `jvm_memory_limit_bytes`, with `namespace`, `k8s_pod_name`, and `jvm_memory_type="heap"`. Limits must be positive. | `count by (__name__) ({__name__=~"jvm_memory_used_bytes\|jvm_memory_limit_bytes",namespace="notifications",jvm_memory_type="heap"})` |
| `otelDbPool` | `db_client_connections_usage` and `db_client_connections_max`, with `namespace`, `k8s_pod_name`, and `pool_name`; usage also needs `state`, including non-idle states. | `count by (__name__) ({__name__=~"db_client_connections_usage\|db_client_connections_max",namespace="notifications"})` |
| `migration` (also needs `kubeState`) | `kube_job_status_failed` and `kube_job_status_succeeded`, with `namespace` and `job_name` matching `migration.jobRegex`. | `count by (__name__) ({__name__=~"kube_job_status_failed\|kube_job_status_succeeded",namespace="notifications",job_name=~".*migrat.*"})` |

DurableQueueNotDraining requires queue depth above zero for the full 30m window. Touching zero resets it.
`durable_runtime_workers_*` is not used because worker counts do not establish queue progress or activity registration.
JvmHeapHigh compares heap used with heap limits per pod and ignores non-positive limits.
DbPoolHigh selects the worst non-idle usage ratio across pools per pod.
MigrationJobFailed suppresses failures once the same Job has succeeded. During an in-flight retry, it can still fire until success is observed.
These new rules are not prefixable and do not repeat per workload.

### Overrides and Example

Override keys use base alert names, even with a prefix. Unknown names or fields fail rendering.
Allowed severities are `warning` and `critical`. Ratio thresholds must be in (0, 1]; percent thresholds must be in (0, 100].
An `enabled: false` override omits a rule. Setting it to true does not bypass source toggles or a zero storage threshold.
Two rendered rules sharing a workload and catalogue ID cannot have the same final severity.
Overrides replace the threshold, duration, severity and tier independently. Descriptions keep their catalogue duration text.
`tier` accepts P1, P2 or P3 in catalogue and workload overrides. P1 forces severity critical.
Without a tier override, critical derives P2 and warning derives P3.

```yaml
service:
  name: api
  short: api
catalogue:
  enabled: true
  alertPrefix: Backend
  container: app
  podRegex: "api-.*"
  sources:
    rds: true
  rds:
    storageWarningBytes: 6442450944
    storageCriticalBytes: 3221225472
  overrides:
    MemoryNearLimit:
      threshold: 0.9
      for: 10m
      severity: critical
    HttpP95Slow:
      enabled: false
```

This renders BackendMemoryNearLimit at ratio 0.9 for 10m with tier P2.
Cloud alert names stay unprefixed.
Set `catalogue.rds.diskSizeGiB` to derive free storage thresholds using `warningPercent` (30) and `criticalPercent` (20).
For a 20 GiB disk, defaults give 6442450944 and 4294967296 bytes.
Explicit nonzero `storageWarningBytes` and `storageCriticalBytes` take precedence over derived bytes.
RDS storage autoscaling grows disks below 10% free. The default 30/20 thresholds fire during normal growth cycles; lower the percents for autoscaling tenants.
You may also pass numeric byte values directly.
For example, 30 GiB allocated storage gives 6442450944 bytes at 20% and 3221225472 bytes at 10%.
The chart does not read Terraform state.
An explicit storage alert `threshold` override takes precedence over `rds.storageWarningBytes` or `rds.storageCriticalBytes`.

### Production Caveat

Where kube-state metrics are not yet tenant-visible in production, set `catalogue.sources.kubeState: false`.
This omits the four kubeState rules and CpuHigh. Enable the source only after its metrics are available to the tenant.

### Inhibition

With both `catalogue.enabled` and `catalogue.inhibit` true, the namespace AlertmanagerConfig adds an inhibit rule.
A critical alert with a nonempty `catalogue_id` suppresses warning notifications with equal `namespace`, `catalogue_id`, `pod`, `dimension_DBInstanceIdentifier`, and `dimension_CacheClusterId`.
Absent labels compare equal. Resource labels keep one database or cache from muting another.
When workloads are set, `workload` must also match for inhibition.
The four shared-ID pairs are RDS CPU, RDS storage, ElastiCache CPU, and ElastiCache memory.
Every catalogue rule carries `namespace`, `severity`, `tier`, and `catalogue_id` labels.
Consumer rules without `catalogue_id` are not inhibited by this rule.
One OOM event can still page twice: ContainerRestarting is critical and OomKilled is warning, with different catalogue IDs.
This double page is accepted. Set `catalogue.inhibit: false` to omit catalogue inhibition.

## Consumer CI check

From 0.15.0, tenant values files must set `grafanaOrgId` to the release's positive Grafana organization ID.

Call the reusable workflow from a job in your repository:

```yaml
jobs:
  alerts:
    permissions:
      contents: read
    uses: spartan-stratos/helm-charts/.github/workflows/_spartan-alerts-check.yml@<40-char sha> # spartan-alerts-0.4.1
    with:
      helm-charts-ref: <40-char sha>
      values-files: deploy/alerts.yaml
      namespace: notifications
      release-name: alerts
      service-names: api
      tests-file: tests/alerts.test.yaml
```

Replace both `<40-char sha>` placeholders with the same full commit SHA for the release.
The placeholder is deliberate: select the release commit after publication rather than a mutable tag.
Paths are relative to the caller checkout. `values-files` and `service-names` accept newline-separated lists using YAML block scalars.
`helm-charts-ref`, `values-files`, and `namespace` are required. `release-name` defaults to `alerts`.
`service-names` and `tests-file` are optional. Omit `tests-file` if no consumer promtool tests exist.
`log-rules-lanes` optionally maps rule file names to namespaces with newline or comma separated `<file-glob>=<namespace>` entries; the local flag is `--log-rule-lanes`.
Loki rule ConfigMaps are linted using these namespaces, or the release namespace when omitted. Globs match data keys such as `api.yaml`.
`runs-on` is optional and defaults to `ubuntu-latest`. Pass a JSON string to run on another Linux amd64 or arm64 runner, for example `runs-on: '["self-hosted","linux"]'`.
The job needs `bash`, `curl`, `tar`, `sha256sum`, `git` and `python3` with `venv`. It downloads pinned `helm`, `yq` and `promtool` builds into the runner's temp directory and needs no `sudo`.
The caller org's Actions policy must allow this workflow.
For generated values, generate and upload a separate artifact per environment in your own job:

```yaml
jobs:
  generate:
    runs-on: ubuntu-latest
    permissions:
      contents: read
    strategy:
      matrix:
        env: [dev, prod]
    steps:
      - uses: actions/checkout@v4
      - run: bash scripts/generate-alert-values.sh
        env:
          ENVIRONMENT: ${{ matrix.env }}
      - uses: actions/upload-artifact@v4
        with:
          name: alerts-values-${{ matrix.env }}
          path: generated
          if-no-files-found: error
  alerts:
    needs: generate
    permissions:
      contents: read
    strategy:
      matrix:
        env: [dev, prod]
    uses: spartan-stratos/helm-charts/.github/workflows/_spartan-alerts-check.yml@<sha> # spartan-alerts-0.4.1
    with:
      helm-charts-ref: <sha>
      values-artifact: alerts-values-${{ matrix.env }}
      values-files: alerts-values.yaml
      namespace: ${{ matrix.env }}
```

Replace both `<sha>` placeholders with the same full release commit SHA and provide `scripts/generate-alert-values.sh` in the caller repository to write `generated/alerts-values.yaml` using `ENVIRONMENT`.
`values-artifact` defaults to empty; when set, its contents download into the caller checkout root before checks, so `values-files` and `tests-file` resolve there.
Upload a directory containing `generated/` if your input paths include that prefix; uploading `generated` itself places its contents at the checkout root.
There is no `prepare-command` because executing caller-provided shell inside the shared workflow creates a script-injection surface; callers generate files in their own job.

The checks catch unpinned selectors, missing namespace labels, and promtool failures.
They render the chart from the pinned checkout, validate scope, and run promtool rule checks and optional rule tests.

## Slack Metrics link verification

Invariant: the Metrics link's query returns the series that fired the alert. `files/tests/test-rules.sh` (run by CI) enforces it in three layers:

- Every catalogue rule (by catalogue id and severity) must have a firing fixture in a `*.test.yaml`; `explore-fixtures.go` adds a `promql_expr_test` to each, requiring the rule's `explore_expr` and its `ALERTS{...}` fallback selector to return at least one series at the firing time. A rule with no firing fixture fails the run.
- `alert-corpus.go` renders the Metrics link for every alert the fixtures fire (catalogue and lgtm-stack) plus the label sets in `alert-label-shapes.yaml`. Each generated matcher must exist on the alert with the same value, `explore_expr` must pass through byte for byte, and only the HPA branch may fall back to the release namespace.
- `mutation-check.sh` reintroduces known defects (injected namespace, collapsed whitespace, matcher on a missing label, rule without fixture, `explore_expr` matching nothing) and requires each to fail.

To cover a new catalogue rule, add a "fires" test with its series and `exp_alerts` to `catalogue-rules.test.yaml`. To cover another label shape (a kube-prometheus-stack default or a user group), add an entry to `alert-label-shapes.yaml`.

## Upgrading the Chart

```sh
helm upgrade alerts ./charts/spartan-alerts -n notifications -f values.yaml
```

### Migrating to 0.15.0

Set `grafanaOrgId` to the release's positive Grafana organization ID before upgrading.
Unset or empty values now fail rendering because Slack notifications require evidence links.
A release bumped to 0.15.0 without this value fails its Argo CD sync.
Before merging the bump, render with the release's values file alone, with no `--set grafanaOrgId`, and expect success.
A failure means `grafanaOrgId` is missing from the values file.

### Migrating to 0.5.0

In 0.4.1, unset `service.short` defaulted to `service` for every consumer; in 0.5.0, it derives from `service.name` with a leading `service-` removed.
Consumers with unset `service.short` and `service.name` other than exactly `service` get new Alertmanager receiver, route and AlertmanagerConfig names on upgrade.
Set `service.short: service` explicitly to keep the old names.
Keep the same platform-passed `service.name`, `slack.secretName` and `grafanaUrl` when removing external token substitution.
Consumer groups can now retain supported tokens directly.
The compatibility fixtures compare a tenant that renders values with envsubst today against platform values with chart-expanded tokens.
See `files/tests/tenant-envsubst-values.yaml` and `files/tests/tenant-platform-values.yaml`.
`catalogue.workloads[].enabled` defaults to true. Set false to omit that workload's perWorkload rules.
Validation still checks disabled entries. Disabling every workload omits all perWorkload rules without scalar fallback.
Lists do not merge across values files; a per-environment change must restate the whole workload list.
RDS disk size and tier overrides are opt-in; explicit existing byte thresholds and default labels keep their behavior.

### Migrating to 0.4.0

Existing scalar catalogue values retain their output. New sources are opt-in.
AlertmanagerConfig changes only when `catalogue.workloads` is non-empty.
When adopting workloads, remove scalar container and podRegex values and check selector non-overlap.
Workload labels change alert identity, so existing workload alerts resolve and refire once.
Remove matching consumer rules when enabling the new sources to avoid duplicate alerts.

### Migrating to 0.3.0

The catalogue is disabled by default. Existing `groups` and routing stay unchanged when no new values are set.
When adopting it, remove duplicate rules from `groups` in the same change.
New catalogue labels change alert identity, so firing alerts resolve and refire once at cutover.
Match existing alert names with `alertPrefix` where needed, and supply container and pod selectors before enabling workload sources.
In 0.3.0, keep migration, queue, JVM heap, and connection pool rules in consumer `groups`. Version 0.4.0 adds opt-in sources for these rules.

## Opt-in hourly log volume

Set `logVolume.enabled: true` with `service.name` and `env` to add the Loki group `<service>-log-volume-<env>`.
It uses the existing `loki_rule` ConfigMap discovery path and requires the tenant Loki ruler and namespace-watching rules sidecar.
The default selector uses structured `k8s_namespace_name` metadata. Selector overrides must retain namespace scoping.

| Value | Default | Purpose |
| --- | --- | --- |
| `logVolume.enabled` | `false` | Add two LogQL byte-count alerts |
| `logVolume.selector` | `{service_name=~"${SERVICE_NAME}.*"} \| k8s_namespace_name="${NAMESPACE}"` | Selector and pipeline, with existing group tokens |
| `logVolume.mibPerHour` | `25` | Hourly ceiling in MiB, where 1 MiB is 1048576 bytes |
| `logVolume.for` | `30m` | Ceiling breach duration |
| `logVolume.severity` | `warning` | Severity for both rules |
| `logVolume.tier` | `P3` | Tier for both rules |
| `logVolume.surgeFactor` | `5` | Multiplier of the previous seven-day hourly mean |
| `logVolume.floorMib` | `5` | Minimum hourly MiB for a surge |
| `logVolume.surgeFor` | `30m` | Surge breach duration |

`LogVolumeHourlyHigh` compares the last hour's bytes with the ceiling.
`LogVolumeHourlySurge` requires both the relative threshold and absolute floor to be exceeded.
Its baseline is the previous seven days' bytes divided by 168, excluding the current hour with `offset 1h`.
No matching streams produce no alert. Annotations contain byte thresholds only, never log content.

This option adds one group with two rules. The default log catalogue adds one group with five rules.
Account for custom `logRules.configMaps` and other releases before enabling: each tenant allows at most 10 groups and 10 rules.
These two options together consume two groups and seven rules, leaving three rules for custom alerts.
Disable overlapping catalogue volume rules to avoid duplicate notifications.
With this option off, no extra resources are rendered; chart-version labels still follow the release version.

## Uninstalling the Chart

```sh
helm uninstall alerts -n notifications
```
