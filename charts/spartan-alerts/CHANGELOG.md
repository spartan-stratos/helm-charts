# Changelog

All notable changes to this chart will be documented in this file.

## 0.21.0 (2026-12-31)

### Features

* Set `slack.enabled: false` to use central alert delivery while retaining catalogue inhibition and omitting webhook secret synchronization.

## 0.20.3 (2026-12-31)

### Bug Fixes

* `LogOutOfMemory` no longer fires when a JVM prints its flags at startup. The default `logCatalogue.oomPattern` now needs a word boundary, so flag names such as `HeapDumpOnOutOfMemoryError` do not match. Real `java.lang.OutOfMemoryError` and `StackOverflowError` lines still do.

## 0.20.2 (2026-12-31)

### Bug Fixes

* Alerts with an expression over 1000 characters get a metric link to its first `and` condition. An expression with a top-level `or` or a comment gets no link.

## 0.20.1 (2026-12-30)

### Bug Fixes

* Slack metric alert titles open the matching metric when no trace query or dashboard link is set. Log alert titles keep opening logs.

## 0.20.0 (2026-12-28)

### Features

* `disabledGroupAlerts` turns off single alerts under `groups` for one environment. It maps an alert name to a reason, and an unknown name or a blank reason fails rendering.

### Bug Fixes

* `DurableQueueNotDraining` and `DurableActivitiesNotRegistered` select on the namespace alone unless `catalogue.serviceName` is set. Before, they also required `service_name` to equal `service.name`, so they never fired for a service that reports another value.
* A leading `#` in `slack.channel` is removed, so the channel no longer renders with two.

## 0.19.0 (2026-12-25)

### Features

* Catalogue summaries show the measured value in the rule's unit alongside the configured threshold. CloudWatch percentages stay on their 0-100 scale.
* Catalogue and workload overrides accept per-rule `runbookUrl` (HTTPS) and `dashboardUrl` (Grafana path, with namespace expansion). Workload values take precedence.
* Opt-in `latencyBudget` adds fast and slow burn alerts for a 99% under 1 second latency SLO, with links to slow server traces.

### Bug Fixes

* `Http5xx` summaries show the error count over five minutes without formatting it as a percentage.
* `NoReadyPods` now also fires for Running but unready pods. Absent readiness series count as zero only with current namespace pod-phase metrics and readiness metrics seen within the last day. It stays silent when readiness metrics were never collected or were last seen more than a day ago.
* One unused `-service` AlertmanagerConfig per release is pruned on upgrade, with no change in alert delivery. The `-namespace` configuration is unchanged.

## 0.18.1 (2026-12-25)

### Bug Fixes

* Use each log rule's expanded selector in Slack Logs links so namespace-wide alerts include matching lines from every service.

## 0.18.0 (2026-12-24)

### Features

* `podsMissing` and `errorBudget` are on by default, so every consumer with the catalogue enabled gains `PodsMissing`, `ApiErrorBudgetFastBurn` and `ApiErrorBudgetSlowBurn`. They also need the `kubeState` and `http` sources.
* A consumer that defines an alert with the same final name under `groups` keeps its own, and the catalogue leaves that one out.

## 0.17.0 (2026-12-24)

### Features

* `catalogue.sources.podsMissing` alerts per workload when no Running pod is left. `catalogue.sources.errorBudget` adds fast and slow burn alerts for a 99.5% SLO on 5xx responses. Both are off by default.

### Bug Fixes

* `compat-test.sh` compares two versions that both carry the log level clause.

## 0.16.0 (2026-12-24)

### Features

* `httpLatency.tiers` renders p95 alerts per route group. One tier can take the remaining routes, and an environment file can override one field of one tier. Slack opens slow traces and the latency graph for the route that fired.
* `logCatalogue.errorMatch: level` counts error bursts by detected log level, and the Slack Logs link shows only those lines. The default stays `text`.

### Bug Fixes

* Alerts under `groups` link to their own metric in Slack. Before, the Metrics link only showed that the alert fired. Expressions over 1000 characters keep the old link.
* The Traces link of `HttpP95Slow` opens slow requests, not failed ones.

## 0.15.6 (2026-12-23)

### Bug Fixes

* Honor annotated trace queries and dashboard links in Slack. Route-based trace links include successful server spans, and dashboard links open in the configured Grafana organization. Trace links in service alerts match the Kubernetes namespace too.

## 0.15.5 (2026-12-21)

### Features

* Pattern-matching log alerts carry `explore_log_filter` so their Slack Logs links show only lines matching the rule's pattern.

## 0.15.4 (2026-12-20)

### Features

* `catalogue.dashboards.pod` sets a `dashboard_url` annotation on pod-level catalogue rules (not NoReadyPods) so Slack links to the pod dashboard. `${NAMESPACE}` expands at render time and `{{ $labels.pod }}` stays a Prometheus template.

## 0.15.3 (2026-12-20)

### Bug Fixes

* Pod Logs links matched no lines in orgs that label the pod `pod`. The pod filter now matches `pod` or `k8s_pod_name`.

## 0.15.2 (2026-12-20)

### Features

* Every Slack alert links to its source metric in Explore. Catalogue rules carry an `explore_expr` annotation (their own expression, kept verbatim); HPA alerts show current, desired and max replicas; other alerts fall back to `ALERTS` filtered by alertname plus the namespace and service labels the alert carries.

## 0.15.1 (2026-12-20)

### Bug Fixes

* Unset `grafanaOrgId` with `grafanaPlatformLogsOrgId` set now fails with the single "grafanaOrgId is required" message. README shows the `grafanaOrgId` default as required.

## 0.15.0 (2026-12-19)

### Breaking Changes

* Require a positive `grafanaOrgId` for Slack evidence links. Unset or empty values now fail rendering.

## 0.14.0 (2026-12-17)

### Bug Fixes

* Slack Logs link for kube-state-metrics alerts: the `pod` label names the exporter pod, not the workload, so the link showed no logs. The link now queries the namespace only.

## 0.13.0 (2026-12-16)

### Features

* Add optional `grafanaPlatformLogsOrgId` for services whose container logs live in another Grafana organization: Slack Logs links query that organization by `namespace` and `pod`. Empty keeps the old links.

## 0.12.0 (2026-12-16)

### Features

* Show the `service_name` label in the Slack alert text when an alert carries it, such as `LogOutOfMemory`. Alerts without the label keep the old text.

## 0.11.0 (2026-12-15)

### Bug Fixes

* Filter service log links by structured `k8s_namespace_name` metadata so logs without a `service_namespace` stream label remain accessible. Pod log queries are unchanged.

## 0.10.0 (2026-12-15)

### Features

* Add optional Slack links to Grafana Explore logs and error traces over each alert window with `grafanaOrgId`.

## 0.9.0 (2026-12-01)

### Features

* Add opt-in service-scoped hourly log volume and seven-day baseline surge alerts, with configurable MiB thresholds and durations.
* Existing rules remain unchanged when `logVolume.enabled` is false.

## 0.8.0 (2026-12-01)

### Features

* Enable namespace-filtered Loki alerts for memory exhaustion, error bursts, hourly volume and daily volume spikes by default.
* Add strict log catalogue values, per-alert disabling and tier overrides, and custom alert name collision checks.

### Migration

* Set `logCatalogue.enabled: false` to opt out. Rules require a tenant-scoped Loki rules sidecar and structured `k8s_namespace_name` metadata.
* Remove conflicting custom log rules or disable their catalogue counterparts before upgrading.

## 0.7.2 (2026-11-30)

### Bug Fixes

* Preserve YAML-special characters in expanded log rule tokens without changing token-free rule output.
* Expand all supported group tokens in `logRules.configMaps[].groups`, including group names, labels and expressions. Literal `${NAME}` tokens in logRules are no longer passed through. Unknown or empty tokens fail rendering and name the groups field. Rules without tokens retain their rendered content.

## 0.7.1 (2026-11-30)

### Features

* The shipped alerts check lints rendered `loki_rule` ConfigMaps with the namespaced-rules lint. The reusable workflow takes an optional `log-rules-lanes` input of `<file-glob>=<namespace>` entries; without it every rule file is checked against the release namespace. Renders without such ConfigMaps are unchanged. No template or default value changes.

## 0.7.0 (2026-11-30)

### Features

* Add opt-in `logRules.configMaps` for plain Loki rule groups labelled `loki_rule: "1"`. Empty by default; existing resources stay unchanged.
* ConfigMaps do nothing unless a Loki rules sidecar watches the target namespace.
* Removing an item prunes its ConfigMap when the alerts Application prunes resources.

## 0.6.3 (2026-11-29)

### Bug Fixes

* `catalogue.httpSelector`, `catalogue.tagProject` and `catalogue.serviceName` now expand `${NAMESPACE}`, `${SERVICE_NAME}` and `${ENV}`. Before, a value such as `namespace="${NAMESPACE}"` reached the query with the token unexpanded.
* README: the `httpSelector` default is `namespace` plus `service_name`, not `service_name` alone.

### Migration

* An unknown token, or one that resolves to empty such as `${ENV}` with `env` unset, in these three fields fails the render and names the field. Values without tokens render unchanged.

## 0.6.2 (2026-11-29)

### Features

* Add the group token `${RUNBOOK_URL}`, expanded from `catalogue.runbookUrl`. A rule can write `runbook_url: '${RUNBOOK_URL}#anchor'` and set the base URL once.

### Migration

* A rule that uses `${RUNBOOK_URL}` with an empty `catalogue.runbookUrl` fails the render. Rules that do not use it are unchanged.

## 0.6.1 (2026-11-27)

### Bug Fixes

* `NoReadyPods` now fires when the namespace still reports pod-phase series but none are Running for the workload. Before, an absent Running series meant the alert never evaluated.
* Missing telemetry still does not page: with no `kube_pod_status_phase` series in the namespace, the alert stays silent.

### Migration

* A namespace scaled fully to zero has no series and still does not fire.
* A workload with all pods gone can now fire while other pods in the namespace keep reporting, including a workload scaled to zero on purpose.

## 0.6.0 (2026-11-26)

### Features

* Show the alert tier after the status in the Slack title, for example `[FIRING:1] [P2] ApiDown (critical)`. Alerts without a `tier` label keep the old title.
* Add `alerting.tierRoutes` for a per-tier repeat interval on the same receiver. Empty by default, so routing is unchanged.
* Consumer rules with a `severity` label and no `tier` label get one: critical is P2, anything else is P3. An explicit tier is kept.

### Migration

* The Slack title changes for every alert that carries a `tier` label, including all catalogue alerts.
* Consumer alerts that had a `severity` and no `tier` now carry a `tier` label, so their alert identity changes and firing alerts resolve and refire once on upgrade.

## 0.5.1 (2026-11-26)

### Features

* Add optional `runs-on` input to the reusable consumer CI check, so a caller can run it on its own runner.
* The check tools install on Linux arm64 as well as amd64, into the runner's temp directory, with no `sudo`.

## 0.5.0 (2026-11-25)

### Features

* Derive service short names and expand tenant tokens in consumer groups.
* Add optional workload disabling, P1-P3 tier overrides and RDS storage percentages.
* Preserve existing resource names and labels for explicit consumer values.

### Migration

* In 0.4.1, unset `service.short` defaulted to `service` for every consumer; in 0.5.0, it derives from `service.name` with a leading `service-` removed.
  Consumers with unset `service.short` and `service.name` other than exactly `service` get new Alertmanager receiver, route and AlertmanagerConfig names on upgrade.
  Set `service.short: service` explicitly to keep the old names.

## 0.4.1 (2026-11-25)

### Features

* Add optional `values-artifact` input to the reusable consumer CI check for caller-generated values and tests.

## 0.4.0 (2026-11-25)

### Fixes

* Catalogue HTTP rules now also select on namespace, so a same-named service in another namespace no longer leaks into them.

### Features

* Add workload-specific catalogue rules and optional durable, JVM heap, database pool, and migration alerts.
* Add reusable consumer CI checks for rendered rules and selector scope.
* Change AlertmanagerConfig grouping, inhibition, and Slack workload text only when `catalogue.workloads` is set to a non-empty list.

## 0.3.0 (2026-11-25)

### Features

* Add an opt-in alert catalogue with source toggles, per-alert overrides, storage thresholds, runbook links, and critical-to-warning inhibition.

## 0.2.0 (2026-11-22)

### Features

* Add optional route matchers and resource name suffixes so releases can share a namespace and route alerts to different channels.

## [0.1.0](https://github.com/spartan-stratos/helm-charts/releases/tag/spartan-alerts-0.1.0) (2026-11-20)

### Features

* Add namespace and service alert routing to Slack, optional webhook secret synchronization, and consumer-supplied PrometheusRule groups.
