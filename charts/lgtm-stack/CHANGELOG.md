# Changelog

All notable changes to this project will be documented in this file.

## 0.66.0 (2027-01-01)

### Features

* `removedTenants` accepts `{id, orgId}` entries to delete a Grafana organization only when its id matches, protecting organizations recreated under the same name. Plain ids keep name-only deletion.

## 0.65.0 (2027-01-01)

### Features

* `project.valueFiles` loads extra Helm values files from the project's repository.
* `retiredLanes` removes tenant environments, their stored namespaces and Slack routes from child Applications without editing tenant declarations.

## 0.64.0 (2027-01-01)

### Features

* `removedTenants` lists tenant ids whose Grafana organization the tenant-orgs job deletes, with its dashboards, datasources and memberships. The default `[]` preserves existing output.

## 0.63.0 (2026-12-31)

### Features

* `tenantsById.<id>.slackRoutes.<env>` adds namespace Slack routes per tenant and environment from merged maps.

## 0.62.0 (2026-12-31)

### Features

* `tenantsById` supports `create: true` to add tenants from merged values files.

## 0.61.1 (2026-12-31)

### Bug Fixes

* `podLogs.excludeNamespaceSet` no longer re-sorts `podLogs.excludeNamespaces`; new keys follow the written list.
* A `tenantsById` id that only holds `namespaces` or `receivers` is no longer passed to the Slack alerting child as an empty map.

## 0.61.0 (2026-12-31)

### Features

* A second values file can add namespaces and receivers to a listed tenant through `tenantsById.<id>`, and exclude pod log namespaces through the `podLogs.excludeNamespaceSet` map. Both are opt-in.

## 0.60.0 (2026-12-31)

### Features

* A platform Slack tenant route can post with a shared bot token to a named channel (`bot: true` with `alerting.slack.bot.secretName`) and can match by Kubernetes `namespaces`. Both are opt-in.

### Bug Fixes

* `LgtmLokiDiscardingLogs` and `LgtmTempoDiscardingSpans` name the tenant that loses data, with one alert per tenant and reason. The tenant is in the `affected_tenant` label, so the alerts stay in the shared channel.

## 0.59.2 (2026-12-30)

### Bug Fixes

* Open metric alerts from Slack in a graph of the alert's metric when no more specific link is available.

## 0.59.1 (2026-12-30)

### Bug Fixes

* Slack alerts are now grouped by tenant namespace as well, so each tenant namespace gets its own message. Alerts without a tenant namespace are grouped as before.
* The TenantNoTelemetry Slack title opens a metrics view (app series arriving, pods ready) instead of the tenant logs.

## 0.59.0 (2026-12-30)

### Features

* The gateway can collect tenant Kubernetes Warning events into tenant Loki logs. Slack Logs links then show pod events even when a container never started. Collection is opt-in and requires tenant isolation.

## 0.58.0 (2026-12-30)

### Features

* The OTel Operator runs 2 replicas on different nodes where it can, with a PodDisruptionBudget. A node drain takes one replica at a time, so the other keeps injecting agents into new pods. The pod webhook stays fail-open, so `PodMissingInstrumentation` still covers a missed pod.

## 0.57.2 (2026-12-27)

### Bug Fixes

* Trace to logs links search by trace id, so they also find pod logs whose service name differs from the trace. Existing tenant orgs are updated once.
* The service dashboard Logs panel also shows the backend pod logs of the service's namespaces.

## 0.57.1 (2026-12-26)

### Bug Fixes

* The live Slack link check reads ruler rules and opens query connections in parallel. Empty results for TenantNoTelemetry are unproven because the alert means no telemetry is arriving.
* Timed-out link queries retry once sequentially after parallel queries finish, stopping after three retries time out again.

## 0.57.0 (2026-12-26)

### Features

* `addons.instrumentation.javaExtensions` adds Java agent extensions to the shared `monitoring/default` Instrumentation. The default is empty and renders the same output as before. An app that loads its own extension needs its own Instrumentation.

## 0.56.1 (2026-12-26)

### Bug Fixes

* The live Slack link check now includes alerting rules from every Thanos ruler and reports unreadable rulers instead of leaving their links unchecked.

## 0.56.0 (2026-12-25)

### Features

* Isolated Kubernetes gateway lanes redact credential query values in span attributes `url.full`, `url.query`, `http.url` and `http.target` by default. Secrets in the URL path are not covered.

## 0.55.1 (2026-12-25)

### Bug Fixes

* Tenant orgs now draw the service graph panel because their Tempo data source names the Prometheus data source. Existing orgs are updated on the next sync.

## 0.55.0 (2026-12-25)

### Features

* Optional `tenantDefaults` derives receiver credentials and Grafana groups from tenant ids and receiver names. Explicit values always win.

## 0.54.14 (2026-12-25)

### Bug Fixes

* Grafana runs 13.2.9 instead of 13.2.2. It fixes CVE-2026-142621, where a Viewer can run code on the server through SQL expressions, and the other security fixes released since 13.2.2.

## 0.54.13 (2026-12-25)

### Features

* A tenant Slack route can set `exclusive: true` to keep the tenant's alerts out of the shared channel. The default keeps both.

## 0.54.12 (2026-12-25)

### Bug Fixes

* With `alerting.heartbeat.enabled`, only a `Watchdog` from the platform Prometheus reaches `watchdog-sns`. A `Watchdog` from any other source is dropped, so it cannot keep the heartbeat alive.
* The Slack title, Logs and grouped Logs links of `TenantNoTelemetry` search the tenant namespace instead of the monitoring namespace. A group that mixes tenant namespaces has no grouped link.

## 0.54.11 (2026-12-25)

### Bug Fixes

* The live Slack link check reports an empty Logs link as UNPROVEN, `quiet-window`, when the same query finds logs in the last 24 hours. It stays FAIL when there are none.

## 0.54.10 (2026-12-24)

### Bug Fixes

* The live Slack link check waits up to 60 seconds for a port-forward, so a slow connection no longer ends it without verdicts.

## 0.54.9 (2026-12-24)

### Bug Fixes

* `TenantNoTelemetry` ignores cluster-side metrics by default, so namespaces without tenant metrics or span metrics alert even when cluster metrics exist.

### Upgrade Notes

* Logs-only namespaces now alert unless excluded through tenant configuration or `alerting.tenantNoTelemetry.excludeMetricNames`. Set the value to an empty string to restore the previous selector.

## 0.54.8 (2026-12-24)

### Bug Fixes

* The OTel operator Application keeps the CA of the collector CRD conversion webhook, so it matches the serving certificate and the Application stays Synced.

### Upgrade Notes

* On a cluster that already runs the operator, copy the CA once, or conversion between collector API versions keeps failing. Set `spec.conversion.webhook.clientConfig.caBundle` of the `opentelemetrycollectors.opentelemetry.io` CRD to `ca.crt` of the Secret `opentelemetry-operator-controller-manager-service-cert`.

## 0.54.7 (2026-12-24)

### Bug Fixes

* Tempo service graph metrics carry the client and server namespace, so service graphs can be filtered by namespace.

### Upgrade Notes

* Service graph series gain `client_k8s_namespace_name` and `server_k8s_namespace_name`, which adds series per namespace pair.
* The `http_request_method` label on service graph series is replaced by `client_http_request_method` and `server_http_request_method`.

## 0.54.6 (2026-12-23)

### Bug Fixes

* Workload alerts keep the `tenant` label of their source metrics, so their links query the right tenant.

### Upgrade Notes

* Alertmanager routes that match on `tenant` now also receive these four alerts.

## 0.54.5 (2026-12-23)

### Features

* Add `files/tests/live-link-check.py`, a manual read-only check that the queries behind deployed Slack links return data.

## 0.54.4 (2026-12-23)

### Bug Fixes

* Trace links in service alerts match the Kubernetes namespace too.

## 0.54.3 (2026-12-23)

### Bug Fixes

* Scrape the Kubernetes `alloy-gateway` with a ServiceMonitor, so its own metrics reach Prometheus.

## 0.54.2 (2026-12-23)

### Bug Fixes

* Persist node collector log read positions across pod replacement.

### Upgrade Notes

* DaemonSet pods are replaced; the first rollout still re-reads logs once, and each node gets the directory `/var/lib/alloy/data`.

## 0.54.1 (2026-12-23)

### Bug Fixes

* Recognize timestamp-prefixed plain log levels in gateway and node collector filters while preserving kept levels.

## 0.54.0 (2026-12-23)

### Features

* Render the gateway config from a second source of the `alloy-gateway` Application instead of embedding it, so the Application stays small as receivers are added. The config and the gateway pod template do not change.

### Upgrade Notes

* `components.alloyGateway.values.alloy.configMap` is now rejected; the chart owns the gateway ConfigMap.
* The AppProject must allow `self.repoURL` as a source. In chart mode the second source always uses this chart's version and ignores `self.targetRevision`.
* Roll back by reverting the chart version, not through ArgoCD history.

## 0.53.1 (2026-12-23)

### Bug Fixes

* Add the Loki trace link and Tempo trace-to-logs link to tenant org datasources, updating existing orgs once.

## 0.53.0 (2026-12-23)

### Features

* Add optional gateway log environment defaults, environment retention and node collector level filtering.
* Add per-namespace node log level overrides and reduce gateway config size by omitting repeated lane comments.

### Bug Fixes

* Preserve mixed-level log bodies when nested JSON or logfmt fields contain a level that is kept.

## 0.52.0 (2026-12-23)

### Features

* Add stack-wide `receiverDefaults` by receiver name for Kubernetes gateway log and trace filters, with per-receiver overrides.

## 0.51.0 (2026-12-23)

### Features

* Add `traceDropRootDbSpans` to Kubernetes gateway receivers to drop parentless, non-error client database spans; off by default.

## 0.50.2 (2026-12-22)

### Bug Fixes

* Select the real Alertmanager in the Slack Silence link; Grafana matches its datasource name case-sensitively.

## 0.50.1 (2026-12-22)

### Bug Fixes

* Link a Loki log line to its trace by matching the JSON body, since the label matcher does not read structured metadata.

## 0.50.0 (2026-12-22)

### Features

* Add `podLogs.excludeNamespaces` to stop node Alloy from tailing pod logs in selected namespaces, with exact matching and namespace name validation.

## 0.49.3 (2026-12-22)

### Bug Fixes

* Open Slack alert-list and Silence links in Grafana organization 1.

## 0.49.2 (2026-12-22)

### Bug Fixes

* Open namespace-only alert title and Logs links in the matching Grafana organization.

## 0.49.1 (2026-12-22)

### Bug Fixes

* Keep pod dashboard queries and links scoped to tenant-stamped metrics and import dashboards without missing folders.
* Import the service RED dashboard alongside opted-in pod dashboards and keep their Slack links in the tenant organization. Namespace dashboard links stay in organization 1 because that dashboard is not imported into tenant organizations.

## 0.49.0 (2026-12-22)

### Features

* Import the pod dashboard into opted-in tenant organizations through the existing provisioning job. Slack pod Dashboard links support either `grafana.orgId` or `grafana.linkOrgId`, without a per-tenant sidecar.

## 0.48.1 (2026-12-22)

### Bug Fixes

* Slack pod Dashboard links for `alerting.slack.sharedNamespaces` now open organization 1. Set `alerting.slack.sharedPodDashboardOrgId` to another non-negative integer to customize it, or 0 to disable it. Tenant `grafana.podDashboard` lookups take precedence.

## 0.48.0 (2026-12-21)

### Features

* Add hub alerts for dropped tenant ruler alerts, slow rule groups, stalled evaluations and failed Alertmanager notifications, including the failing integration.

## 0.47.0 (2026-12-21)

### Features

* Slack alerts with a `horizontalpodautoscaler` label (for example KubeHpaMaxedOut) now link to that HPA's current, desired, min and max replicas and scope the Logs panes to the HPA's own pods, instead of the generic namespace dashboard and namespace-wide logs. Other alerts render unchanged.

## 0.46.2 (2026-12-20)

### Features

* New `tenants[].grafana.podDashboard` (needs `grafana.orgId`). The Slack Dashboard link of that tenant's pod alerts now carries `&orgId=<tenant org>`, so it opens the pod dashboard in the tenant org. Other tenants are unchanged.

## 0.46.1 (2026-12-20)

### Bug Fixes

* Tenant pod Logs links matched no lines in orgs that label the pod `pod`. The pod filter now matches `pod` or `k8s_pod_name`. Platform org links are unchanged.

## 0.46.0 (2026-12-18)

### Features

* The Slack title link falls back to the stock `Kubernetes / Compute Resources / Namespace (Pods)` dashboard in organization 1 (`var-namespace`, same window as the node link) for an alert with a `namespace` or `exported_namespace` when no earlier step matched, before the Grafana alert list.

## 0.45.0 (2026-12-18)

### Features

* The Slack title link now opens the most specific target: the trace, then the alert `dashboard_url`, then Logs only when the query is specific (a tenant query, a pod that is not a kube-state-metrics pod, or a `log_filter`), then the node dashboard, then the Grafana alert list. Namespace-only alerts no longer open namespace-wide logs from the title; their `Logs` text link is unchanged.

## 0.44.0 (2026-12-18)

### Features

* Slack messages with more than three alerts add one `Logs (all N alerts)` link after the alert list, so the fourth and later alerts keep a usable Logs link. It queries the whole namespace without a pod filter, uses the tenant organization when one resolves (else organization 1) and starts 15 minutes before the earliest alert. The three per-alert link cap is unchanged.

## 0.43.0 (2026-12-18)

### Bug Fixes

* Slack alerts for a tenant namespace now open the tenant Grafana organization: the title link and `Logs` use the tenant org, and the main-org stdout query moves to `Logs (main)`. Alerts without a tenant organization are unchanged.

## 0.42.0 (2026-12-17)

### Features

* Add optional `tenants[].grafana.linkNamespaces`: extra namespaces that get the tenant-org Slack `Logs` link into the tenant organization. The list feeds only the Slack organization lookup; log pipelines, rules and routes are unchanged. It follows `tenantLogsLink` and the same organization ID as `namespaces`.

## 0.41.0 (2026-12-17)

### Bug Fixes

* Slack Logs link for kube-state-metrics alerts (for example `KubeHpaMaxedOut`): the `pod` label names the exporter pod, not the workload, so the link showed no logs. The link now queries the namespace only.

## 0.40.0 (2026-12-17)

### Features

* Slack Logs links for the stack alerts (`LgtmLokiDiscardingLogs`, `LgtmTempoDiscardingSpans`, `LgtmAlloyLokiWriteFailing`, `LgtmAlloyOtlpExportFailing`): the rules now carry `namespace: monitoring`. Platform alerts with only `exported_namespace` (External Secrets) link to that namespace's logs in the main org.

## 0.39.0 (2026-12-16)

### Features

* Read Slack routes from `tenantsById.<id>.alerting` after the existing list, in sorted tenant id order. Reject routes for the same tenant in both sources and map routes without a channel. Empty maps preserve existing route output.

## 0.38.0 (2026-12-16)

### Features

* Add optional `tenants[].grafana.tenantLogsLink`. Set `false` to drop the `Logs (tenant)` link for that tenant's namespaces when its organization holds no logs for them. Default `true`.

## 0.37.0 (2026-12-15)

### Fixes

* Skip `TenantNoTelemetry` for source namespaces whose receivers all stamp telemetry into another namespace, preserving alerts for namespaces that can still receive telemetry directly.

## 0.36.0 (2026-12-15)

### Fixes

* Namespace-scoped service alert log links filter `k8s_namespace_name` structured metadata so logs without a `service_namespace` stream label are included.

## 0.35.0 (2026-12-15)

### Features

* Node alerts link to the node dashboard and alert time window when no dashboard annotation exists. Node-labelled platform alerts omit pod log links.

## 0.34.0 (2026-12-15)

### Features

* Slack alerts without a tenant label from a tenant-owned namespace link to platform logs, and also to the tenant organization logs (`Logs (tenant)`) when that tenant has `grafana.orgId` or `grafana.linkOrgId`.

## 0.33.0 (2026-12-15)

### Features

* Slack alerts without a tenant label link to platform organization logs for namespaces outside tenant ownership, covering pod stdout and OTLP logs.

## 0.32.0 (2026-12-15)

### Features

* Add optional `tenants[].grafana.linkOrgId` for Slack Explore links without dashboard delivery; use the ID logged by the tenant-orgs job.
* Slack alerts link to tenant Grafana Explore logs and annotated error or slow traces. Links start 15 minutes before the alert and end now while firing or at resolution. Unknown tenant organizations omit Explore links.

## 0.31.0 (2026-12-10)

### Features

* Add platform-owned Slack tenant routes to the global AlertmanagerConfig. Exact label matchers require tenant; matching alerts continue to shared routes. Webhooks reference existing monitoring Secrets. Empty tenant routes preserve existing output.

## 0.30.0 (2026-12-10)

### Features

* Preserve `tenant`, `namespace` and `service` in RED recordings and joins so same-name services are evaluated separately and alerts inherit namespace routing. ECS retains tenant without inventing a namespace. Explicit service namespace mappings supply a namespace only for namespace-less series, preventing duplicate alert label sets when a mapped service also runs in multiple namespaces. Per-service threshold overrides remain unchanged.

## 0.29.0 (2026-12-06)

### Features

* Add `argocd.revisionHistoryLimit` (default 3) to every child Application. Each history entry copies the whole source with its inline values, so the gateway Application passed the etcd object limit at ArgoCD's default of 10 and could no longer sync (`etcdserver: request is too large`). Set it to null to keep the ArgoCD default.

## 0.28.0 (2026-12-01)

### Features

* Add optional per-receiver `logDropLevels` and `logKeepPatterns` to Kubernetes gateway lanes, including legacy tenant lanes. Empty lists preserve existing output. Filtering runs before attribute stamping and respects severity text, JSON level, then logfmt level.
* Error and fatal drops require `allowDropErrorLevels: true`; body keep patterns always preserve matching records. Unknown levels fail rendering.

## 0.27.0 (2026-11-30)

### Features

* Add `grafana.orgMapping.flat` (boolean, default false) for all tenant organizations. Viewers remain read-only; editors become organization Editors. Tenant dashboards use one root provider without a home dashboard. Provisioning skips all folder API calls. Default-off renders are unchanged.
* Switching flat mode back to false re-runs folder locking, including every root folder tenants created while flat. No folders, dashboards or ACLs are deleted.

## 0.26.1 (2026-11-30)

### Bug Fixes

* `files/tests/test-loki-rules-load.sh` now accepts a rule directory with several files; the expected group and rule lists were wrong because `yq` printed a `---` separator between inputs.
* `files/tests/lint-namespaced-rules.sh` gains an optional repeatable `--lane <file-glob>=<namespace>`: a file named for a lane may carry only that namespace in its label and filters. Without it, behaviour is unchanged.
* Both test scripts are now executable. No template change; renders are byte-identical to 0.26.0.

## 0.26.0 (2026-11-30)

### Features

* Add per-tenant `tenants[].logRules.namespaced` (bool, default absent, not in `values.yaml`). With `logRules.namespacedTenants: false` it enables the namespaced log rule path for that one tenant only: its `rules-<id>` sidecar, mount, override, and Role/RoleBinding in its `ruleNamespaces`. Other tenants stay off. Absent everywhere, renders are byte-identical to 0.25.0.
* Rendering fails when `namespaced` is not a boolean, or is true without `logRules.enabled`, without `namespaces`, or without an explicit non-empty `ruleNamespaces`. `logRules.namespacedTenants: false` now needs an `ecs` or `namespaced` opt-in.
* Add `files/tests/lint-namespaced-rules.sh` to check a tenant's rule files (static namespace label, `| k8s_namespace_name` pipeline filter, severity, limits). Opting in or changing `ruleNamespaces` restarts Loki once; later ConfigMap edits do not. Never revert the chart pin while the key is set.

## 0.25.0 (2026-11-30)

### Features

* Add opt-in `tenants[].grafana.ecsDashboards.enabled` (default off, not in `values.yaml`): an ECS-only tenant with a Grafana org id and no `namespaces` gets dashboards from the unlabelled ConfigMap `grafana-ecs-dashboards-<id>` in the Grafana namespace, mounted optional and read-only at `/var/lib/grafana-tenant-dashboards/<id>` and read by a file provider on the tenant org and folder, plus the protected home dashboard. No sidecar is added; the ConfigMap is never labelled `grafana_dashboard`.
* An org id now needs either `namespaces` or this source. Rendering fails for the source with a missing, duplicate or `1` org id, with `namespaces` or `ruleNamespaces`, without the tenant's own `viewers` or `editors`, with unknown keys, or with a user dashboard provider or `extraVolumeMounts` aimed at the tenant dashboards path. `extraContainers` is omitted when no tenant has a sidecar. Renders without the opt-in are byte-identical to 0.24.0. Adding or removing the source restarts Grafana; roll back by removing `orgId` and the source in one commit.

## 0.24.0 (2026-11-30)

### Features

* Add opt-in `alerting.heartbeat` (default off, not in `values.yaml`): Alertmanager sends the always-firing Watchdog alert to an AWS SNS topic using IRSA credentials. Inputs: `topicArn`, `region`, `roleArn` (all required when enabled) and `repeatInterval` (default `5m`). The receiver `watchdog-sns` and a first Watchdog route are added to the global `slack` AlertmanagerConfig, and the Alertmanager ServiceAccount gets the `eks.amazonaws.com/role-arn` annotation. Disabled renders are byte-identical to 0.23.1.
* Rendering fails when enabled without `alerting.slack.enabled`, with a missing or inconsistent topic, region or role (region and account must match the topic), a non-positive `repeatInterval`, a conflicting role annotation or `serviceAccount.create: false`. Enabling restarts Alertmanager once for the new annotation; rollback is `enabled: false`.

## 0.23.1 (2026-11-30)

### Fixes

* No template change. Republishes the 0.23.0 contents because the release run for 0.23.0 failed before the chart index was updated. The release workflow now skips releases that already exist (`skip_existing`).

## 0.23.0 (2026-11-30)

### Features

* Add opt-in `logRules.namespacedTenants` (default true, not in `values.yaml`). Set it to false, with `logRules.enabled: true` and at least one tenant with `logRules.ecs.enabled: true`, to switch off only the namespaced path: no per-tenant sidecar, namespaced mount or override, and no per-namespace Role or RoleBinding. The platform canary, `LokiLogRulesNotLoaded`, the ECS mount, override and `LokiEcsLogRulesNotLoaded` stay. Absent or true renders unchanged. Changing it restarts Loki.
* Rendering fails when the knob is not a boolean, or is false with no ECS opt-in.

## 0.22.0 (2026-11-30)

### Features

* Add opt-in `tenants[].logRules.ecs.enabled` so an ECS-only tenant with no Kubernetes namespace gets Loki ruler rules. The chart mounts the platform-owned ConfigMap `loki-rules-ecs-<id>` (optional) at `/rules/<id>`; rule content is delivered by the hub, not by this chart. Enabling or disabling it restarts Loki.
* ECS rule alerts keep only alerts with no `namespace` label whose `env` and `service` match the tenant's ECS receivers, and `tenant` is overwritten. Combining it with `namespaces` or `ruleNamespaces`, with `logRules.enabled` false, or with no ECS receiver fails rendering. Unknown `logRules` keys fail rendering.
* Add the per-tenant alert `LokiEcsLogRulesNotLoaded`, and render the `lgtm-log-rules` addon for ECS-only tenants. Kubernetes tenants render unchanged.
* Add `files/tests/test-loki-rules-load.sh`, which loads a rule directory into a pinned Loki and fails on a malformed or cross-tenant-visible rule, run in PR CI.

## 0.21.0 (2026-11-27)

### Features

* Add opt-in authenticated ECS receivers with account, cluster, service and long task ARN validation across metrics, logs and traces. Kubernetes receivers remain the default and render unchanged.
* Bound and normalize ECS resource, log-record/span/datapoint and instrumentation-scope attributes, preserve per-task metric identity, and stamp receiver-owned tenant/environment labels. Retain 20 common business dimensions plus trace-only `url.path` for Tempo's existing health-span exclusion; the attribute policy is not body/event/link/exemplar privacy scrubbing.
* Serialize each ECS metric export queue with one consumer to preserve its accepted request order. Senders still own per-series timestamp chronology; Kubernetes queue defaults are unchanged.
* Add pinned Alloy and Prometheus runtime checks to CI. This capability does not provision ECS instrumentation, dashboards or alert routing; remove ECS lanes before downgrading a consumer.
* Separate Kubernetes and ECS gateway profiles into named Helm partials with shared transport and unchanged receiver behavior. Run the heavy ECS runtime check for explicit shared/ECS dependency changes; retain unconditional Helm validation.

## 0.20.0 (2026-11-26)

### Features

* Add `edgePlacement` (nodeSelector and tolerations) for the stateless pods: alloy-gateway, prometheus operator and its admission patch job, kube-state-metrics, OpenTelemetry operator, per-tenant prom-label-proxy and Thanos ruler. Prometheus, Alertmanager, Grafana, Loki and Tempo keep `placement`. Empty renders unchanged.
* When `edgePlacement` is set, its tolerations are also added to the node-exporter and Alloy DaemonSets, and alloy-gateway gets a PodDisruptionBudget (maxUnavailable 1) and a zone topology spread (maxSkew 1, ScheduleAnyway).

## 0.19.1 (2026-11-26)

### Bug Fixes

* `stampNamespace` also overwrites a record-level `namespace` attribute on log records and spans, only where the sender set one. Before, it survived as Loki structured metadata with the sent value. Unset renders unchanged.

## 0.19.0 (2026-11-26)

### Features

* Add optional per-receiver `stampNamespace`. The gateway overwrites `k8s.namespace.name` (and the datapoint `namespace`) with it after the receiver's namespace filter, so a dev receiver on a shared tenant cannot write the prod namespace. Setting it with empty `namespaces` fails rendering. Unset renders unchanged.

## 0.18.0 (2026-11-25)

### Features

* Add opt-in `logRules` with a per-tenant Loki ruler, one sidecar and volume per tenant, and render guards. Per-tenant alert relabeling keeps the tenant namespaces and stamps `tenant`.
* Add canary alerts `LokiRuleListFailing` and `LokiLogRulesNotLoaded`.
* Enabling `logRules` or adding or removing a tenant restarts Loki. A malformed tenant rule stops rule sync for every tenant.

## 0.17.0 (2026-11-25)

### Features

* Stamp `tenant=<id>` on kube-state-metrics and kubelet series for tenant namespaces. Tenant rules are prepended while keeping consumer relabel lists. KSM and kubelet series gain one label.
* Carry the upstream kubelet drop rules in the preset so they survive the tenant stamp.

## 0.16.0 (2026-11-25)

### Features

* Add `tenant` from the Tempo org id and `namespace` from `k8s.namespace.name` to span metrics so tenant rulers can query them. Series grow to one series set per namespace. Tempo restarts once on upgrade.

## 0.15.0 (2026-11-25)

### Features

* Add `TenantNoTelemetry` to the tenant ruler bundle: one warning per tenant namespace when it has sent no series for 15m, held 5m, routed to the shared channel with the namespace in `tenant_namespace`. The selector pins the tenant namespace, because Loki and Tempo self-metrics carry a native `tenant` label in `monitoring` and would otherwise keep it from ever going absent. Covers metrics only; logs and traces are not checked.
* Run the tenant rules through promtool in `test-rules.sh`.

## 0.14.0 (2026-11-25)

### Features

* Add stat panels to the LGTM self-monitoring dashboard: firing alerts, pod restarts, scrape targets down, data dropped, failed notifications, worst container memory and PVC fill, stored size per backend, Prometheus TSDB against its limit, configured retention, history depth, ingest rates, Loki retention last run and node CPU and memory. Health and flow stats read 0 when their series are absent.
* Add the `lgtm_retention_seconds` recording rule for the configured Loki and Tempo retention. The retention stat shows "not reported" until the rule exists.
* Add `files/tests/dashboard-stats.sh`, a promtool test of every stat expression including the absent-series paths, and run it from `test-rules.sh`, which CI already runs.

## 0.13.1 (2026-11-25)

### Bug Fixes

* Reject an invalid `grafana.orgMapping.settleSeconds` when rendering in applications mode with tenant groups, before any Application is applied. Previously the bad value surfaced only as a sync error on the tenant-orgs Application, after Grafana had already rolled. Without tenant groups the setting is unused and still not checked.

## 0.13.0 (2026-11-24)

### BREAKING

* Remove `grafana.orgMapping.enabled`, `grafana.tenantFolders.enabled` and `grafana.tenantDashboards.enabled`. Delete these keys and set `tenants[].grafana.viewers` / `editors` groups instead. With no tenant groups, rendering is unchanged.

### Bug Fixes

* Remove Grafana admin credentials and reload requests from tenant sidecars; poll both tenant providers every 30 seconds.
* Use unique sidecar filenames and distinct tenant dashboard volume and provider prefixes; reject reserved ids and name collisions.
* Clarify that parent folder permission replacement preserves tenant-created sub-folder grants within the confined org.
* Reject overrides of the generated tenant dashboard provider while allowing other dashboard provider keys.
* Validate tenant org ids and namespace boundaries, reject delivery overrides, and assign distinct sidecar health ports.
* Check org ids before datasource writes and fail when an existing admin membership lacks the Admin role.

### Features

* Derive tenant mapping and parent folders from non-empty tenant Grafana viewers or editors groups, with no enable flag. Both tenant group tiers receive org-level Viewer membership, Edit on the parent and no access to other root folders.
* Enable namespace-isolated dashboard sidecars and per-organization file providers per tenant through `tenants[].grafana.orgId`, only with org mapping enabled.
* Protect tenant parent folders with a provisioned home dashboard, delivered only after an existing organization id is configured.
* Reject platform namespace overlap, empty platform namespace lists and conflicting custom sidecars.
* Verify configured tenant organization ids; add the admin before org-header requests and retry folder permission read-back up to 12 times at 10s, keeping the fixed settle for org mapping only.
* Log tenant organization ids for the second onboarding step. Without org ids, org mapping still provisions folders but no dashboard delivery resources. With no tenant groups, rendering is unchanged.

## 0.11.4 (2026-11-23)

### Features

* Verify tenant organizations and wait for Grafana organization mapping to settle when explicitly enabled, without restarting Grafana.

## 0.11.3 (2026-11-23)

### Documentation

- Correct the log namespace query: structured metadata filter for OTLP and Alloy-relayed sidecar logs, stream label only for direct sidecar pushes.

## 0.11.2 (2026-11-23)

### Documentation

- Complete tenant onboarding guidance: shared client chart, secret naming, per-consumer IRSA, cross-account, force-sync, verification and alert routing.

## 0.11.1 (2026-11-23)

### Features

* Add sso.keycloak.buttonName to set the Grafana login button label, default SSO (was Keycloak).

## 0.11.0 (2026-11-23)

### Features

* Add optional Grafana organization membership from Keycloak groups via `grafana.orgMapping.enabled` and `tenants[].grafana.viewers` / `editors`, off by default.

## 0.10.0 (2026-11-23)

### Features

* Add optional gateway htpasswd ExternalSecrets per receiver or legacy tenant, including when gateway ingress is disabled.

## 0.9.1 (2026-11-23)

### Bug Fixes

* Match Prometheus and Alertmanager NetworkPolicies to their live pod labels.

## 0.9.0 (2026-11-23)

### Features

* Add optional backend ingress NetworkPolicies allowing the stack namespace and explicitly allowed namespaces.

### Bug Fixes

* Reject empty tenant receiver lists and receiver paths that do not start with `/`.
* Drop tenant logs and traces without a resource namespace; namespace-less metrics remain accepted.

## 0.8.0 (2026-11-22)

### Features

* Add per-environment gateway receivers with separate credentials, ports and namespace allowlists under one tenant id, with optional ingress paths.

## 0.7.0 (2026-11-22)

### Features

* Scrape tenant rulers and alert on unavailable rulers, rule evaluation failures and alert delivery failures in the shared channel.

## 0.6.0 (2026-11-22)

### Features

* Unclaimed warning and critical alerts now post to the shared webhook as `[UNROUTED]` by default. Set `alerting.slack.unrouted.enabled: false` to keep the old drop.

## 0.5.1 (2026-11-22)

### Bug Fixes

* The legacy Tempo datasource now sends `X-Scope-OrgID: single-tenant`, the id Tempo gives pre-flip traces when authentication is off. It sent `fake` (Loki's id), so legacy trace searches found nothing. The legacy Loki datasource is unchanged.
* `single-tenant` is now a reserved tenant id alongside `fake`: a tenant with that id would read the pre-flip traces.

## 0.5.0 (2026-11-22)

### Breaking changes

* Removed `alerting.slack.toolNamespaces` and `alerting.slack.toolSecretName` (added in 0.4.3). Routing a set of namespaces to their own channel is deployment config: give each namespace its own AlertmanagerConfig with the `spartan-alerts` chart. Rendering with neither value set is unchanged.

## 0.4.2 (2026-11-22)

### Features

* Set `alerting.rules.services.namespaces.<service>: <namespace>` to stamp a `namespace` label on that service's RED alerts. Mapped services get their own alert set (the default set excludes them); unmapped services render unchanged. Needed when Alertmanager uses the OnNamespace matcher strategy.

## 0.4.1 (2026-11-22)

### Features

* Set `alerting.slack.sharedNamespaces` to send only listed namespaces and cluster-level warning and critical alerts to the shared Slack channel. When set, it overrides `ownedNamespaces`.

## 0.4.0 (2026-11-22)

### Features

* Add default-off `addons.grafanaDatasourcesLegacy`: Loki and Tempo datasources send `X-Scope-OrgID: fake` so history written before the auth flip stays readable.
* Document the coordinated auth flip, retention, rollback data gap and tenant verification. No defaults change; the default render differs from 0.3.6 only in the child Applications' `targetRevision`, which tracks the chart version.

## 0.3.6 (2026-11-22)

### Features

* Per-component Application annotations via `components.<key>.annotations` let one Application opt out of controller-wide server-side diff. This avoids dry-run failures when an `ignoreDifferences` rule for `/data` strips a Secret's required keys.

## 0.3.5 (2026-11-21)

### Bug Fixes

* The default Instrumentation carries `java.image` from `addons.instrumentation.javaImage` (default autoinstrumentation-java 2.22.0). An operator with no built-in Java image injected an init container with an empty image and every annotated pod was rejected, so the setting now lives in git instead of on the cluster. Set it empty to omit.

## 0.3.4 (2026-11-21)

### Features

* `alerting.slack.ownedNamespaces` splits the shared Slack route: warning and critical alerts from unowned namespaces still post there, while an owned namespace posts only its critical alerts, so its own AlertmanagerConfig can route warnings to a project channel. Empty by default, which changes nothing. Add a namespace only after its own route exists.

## 0.3.3 (2026-11-21)

### Bug Fixes

* The gateway drops telemetry whose `k8s.namespace.name` is outside the tenant's `namespaces`. Before this, a tenant credential could write series for another namespace, which that namespace's alert rules would then select.

## 0.3.2 (2026-11-21)

### Bug Fixes

* Write the gateway receiver `max_request_body_size` as the string `"4MiB"`. Alloy rejects a bare integer (`unknown unit`), so every gateway pod crash-looped on start; the unit test had asserted the integer.

## 0.3.1 (2026-11-20)

### Bug Fixes

* Give the global Slack AlertmanagerConfig a matcher-free null root, a continuing Slack child route and the four base inhibit rules.
* Copy the gateway metric resource namespace to the datapoint namespace when missing, so tenant ruler selectors match.
* Use the effective Grafana admin Secret name and keys for tenant organization provisioning.
* Document that tenant rules require gateway telemetry and self-contained alerts; tenant rulers do not support recording rules.

### Features

* A PostSync Job creates tenant Grafana organizations and missing Prometheus datasources when the dedicated metrics proxy is enabled.
* `tenantIsolation.enabled` defaults to false, dropping tenant logs and traces and withholding their datasources until backend tenant authentication is enabled.
* Tenant ids must be DNS-1123 labels of at most 30 characters, with no trailing hyphen; `platformTenant` and `fake` are reserved.
* Require tenant ports and reject duplicate tenant ids, duplicate ports, and ports that are not integers in 1024..65535.

## 0.3.0 (2026-11-20)

### Features

* Optional authenticated OTLP/HTTP gateway with dedicated receivers and fixed tenant headers.
* Platform Alloy and Grafana datasources send tenant headers. Backend tenant authentication remains disabled.
* Slack uses the global Alertmanager configuration; other routes are restricted by namespace.

## [0.2.4](https://github.com/spartan-stratos/helm-charts/releases/tag/lgtm-stack-0.2.4) (2026-11-20)

### Bug Fixes

* node-exporter no longer takes `placement.nodeSelector`, only its tolerations, the same as Alloy. With a nodeSelector
  set it ran on the pinned node alone, so host metrics covered one node. Clusters whose node pools carry other taints
  still need a wider toleration, e.g. `components.kubePrometheusStack.values.prometheus-node-exporter.tolerations`
  and `components.alloy.values.controller.tolerations` set to `[{ operator: Exists }]`

## [0.2.3](https://github.com/spartan-stratos/helm-charts/releases/tag/lgtm-stack-0.2.3) (2026-11-09)

### Features

* Grafana loads dashboards from every namespace (`sidecar.dashboards.searchNamespace: ALL`), so a project sharing the
  cluster ships its dashboards from its own GitOps repo into its own namespace, next to its rules. Datasources still
  load only from `monitoring`; the sidecar's ClusterRole is unchanged

### Bug Fixes

* Span metrics leave out health checks (`/health`, `/healthz`, `/livez`, `/readyz`, `/ping`, `/metrics`,
  `/prometheus`, also under `/actuator`) and `OPTIONS` requests, through Tempo's `filter_policies`. Probes and CORS
  preflights inflated the request rate and pulled p95 down on the RED dashboard and in `ServiceErrorRateHigh` /
  `ServiceLatencyHigh`. The spans stay in Tempo

## [0.2.2](https://github.com/spartan-stratos/helm-charts/releases/tag/lgtm-stack-0.2.2) (2026-10-20)

### Bug Fixes

* OTel Operator: its values go to ArgoCD as `helm.values` (a string) instead of `valuesObject`. In `valuesObject` the
  nulls that remove the chart's Helm hook annotations were dropped, so the webhook cert Secret stayed a pre-upgrade
  hook and was regenerated on syncs, while the ignored `caBundle` kept the first CA. The API server then failed the
  webhook TLS (`bad certificate`) and, with `failurePolicy: Ignore`, pods started without an agent

### Upgrading

Clusters on 0.2.1 or older may already have a cert that does not match the `caBundle` (operator log
`tls: bad certificate`, `PodMissingInstrumentation` firing). After syncing 0.2.2, delete the Secret
`opentelemetry-operator-controller-manager-service-cert` and the `opentelemetry-operator-mutation` and
`opentelemetry-operator-validation` webhook configurations so ArgoCD recreates them from one render, restart the
operator, then restart the instrumented workloads.

## [0.2.1](https://github.com/spartan-stratos/helm-charts/releases/tag/lgtm-stack-0.2.1) (2026-10-19)

### Bug Fixes

* Alloy takes only `placement`'s tolerations, not its nodeSelector, so the DaemonSet runs on every node: with a
  nodeSelector it ran only on the pinned node and missed the stdout of pods everywhere else
* Alloy's `k8sattributes` no longer filters to its own node, so OTLP routed from another node (or from Fargate) still
  gets Kubernetes attributes
* Slack messages link to Grafana when `grafana.domain` is set: the title opens the alert rule (it pointed at
  Alertmanager's in-cluster URL), plus `Dashboard` (from a rule's `dashboard_url`) and `Silence` links; the context line
  shows `service` for alerts without a namespace, and messages are grouped by `service` too

### Features

* `stackRules` addon (`lgtm-stack-rules`): `LgtmLokiDiscardingLogs`, `LgtmTempoDiscardingSpans`,
  `LgtmAlloyLokiWriteFailing`, `LgtmAlloyOtlpExportFailing`
* The chart's rules carry `dashboard_url`: RED for service alerts, the Pod dashboard for workload alerts,
  self-monitoring for PVC and stack alerts
* AIX and macOS node dashboards are off

## [0.2.0](https://github.com/spartan-stratos/helm-charts/releases/tag/lgtm-stack-0.2.0) (2026-10-18)

### Features

* Dashboards addon (`addons.dashboards`, Application `lgtm-dashboards`): one ConfigMap per `files/dashboards/<folder>/*.json`,
  loaded by the Grafana sidecar
  * `Services/Service overview (RED)` from Tempo span metrics, with callers, dependencies, error traces and logs
  * `LGTM/LGTM Lite self-monitoring`: node and pod usage, PVCs, Prometheus, Loki, Tempo and Alloy
* Alert rule bundles from `alerting.rules`, each its own Application
  * `services` (`lgtm-service-rules`): `ServiceErrorRateHigh` and `ServiceLatencyHigh` per service from Tempo span
    metrics, warning and critical, with `minRequestRate` and per-service `overrides`
  * `workloads` (`lgtm-workload-rules`): `ContainerImagePullFailing`, `ContainerOOMKilled`, `ContainerMemoryNearLimit`,
    `PodMissingInstrumentation`
* `project`: an Application (`lgtm-project`) syncing the project folder of its GitOps repo, with its dashboards and
  PrometheusRules (Helm, kustomize or plain YAML)

### Bug Fixes

* Alertmanager inhibit rules also match on `service`, so a critical on one service does not hide another's warning

## [0.1.1](https://github.com/spartan-stratos/helm-charts/releases/tag/lgtm-stack-0.1.1) (2026-10-16)

### Bug Fixes

* Annotate Prometheus and Alertmanager with `reloader.stakater.com/auto: "false"`. On a cluster whose Stakater Reloader
  runs with `--auto-reload-all`, every PrometheusRule or AlertmanagerConfig change restarted the pod and left a gap,
  although config-reloader already applies those changes in place

## [0.1.0](https://github.com/spartan-stratos/helm-charts/releases/tag/lgtm-stack-0.1.0) (2026-10-15)

### Features

* Initial LGTM Lite chart: renders one ArgoCD Application per component (kube-prometheus-stack, Grafana, Loki, Alloy,
  Tempo, OpenTelemetry Operator, plus the operator CRDs) with the Spartan presets built in
  * Plain manifests (cluster-info, PVC-fill rules, Grafana datasources, Instrumentation, Slack AlertmanagerConfig) are
    rendered by this chart in addon mode, so the whole stack moves with one chart version
  * `placement` pins every pod; `grafana.domain`, `grafana.ingress` and `grafana.sso` (Keycloak or GitHub) configure
    Grafana; `alerting.slack` adds the Slack receiver
  * `components.<c>.values` is merged last and keeps `false`, `""` and `null`
  * Upstream charts: prometheus-operator-crds 32.0.1, kube-prometheus-stack 91.9.0, grafana 13.2.6, loki 18.13.7,
    alloy 1.13.0, tempo 3.0.0, opentelemetry-operator 0.123.1
