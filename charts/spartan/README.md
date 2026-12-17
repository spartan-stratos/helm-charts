# spartan chart

Provide a simple way to deploy applications base on our demand.

## Introduction

This chart bootstraps a deployment on a [Kubernetes](http://kubernetes.io) cluster using the [Helm](https://helm.sh) package manager.

## Features

- **Flexible Application Deployment**: Deploy any containerized application with customizable configurations
- **Custom Deployment Annotations**: Support for adding custom annotations to deployments for various tool integrations
- **Comprehensive Configuration**: Support for HPA, PDB, PVCs, sidecars, and more
- **Multi-Cloud Support**: Works with AWS, GCP, and other cloud providers

## Prerequisites

- Kubernetes 1.14+
- Helm 3.x

## Get Repo Info

```bash
helm repo add spartan https://spartan-stratos.github.io/helm-charts
helm repo update
```

See [helm repo](https://helm.sh/docs/helm/helm_repo/) for command documentation.

## Installing the Chart

To install the spartan chart using Helm.

```sh
helm install <release_name> spartan/spartan --version <version> -n <namespace> --create-namespace
```

`<release_name>`: The name assigned to a release when install a Helm chart.

## Upgrading the Chart

To upgrade the spartan chart using Helm.

```sh
helm upgrade <release_name> [--install] spartan/spartan --version <version> -n <namespace> -f /values.yaml
```

`/values.yaml`: Points to a specific values file (values.yaml) that contains configuration settings for the Helm chart.

`--install`: Tell Helm to install the chart if the specified release does not exist.

> **Upgrading to 0.10.0 or later from 0.9.x**, on a release that uses `hooks` together with any
> `asFile` / `asEnv` flag, needs a one-time migration: the ConfigMaps and Secrets were previously
> created as hook resources and carry no release-ownership metadata. A plain `helm upgrade` stops
> with `invalid ownership metadata`. See the CHANGELOG entry for 0.10.0 for the exact steps and the
> measured behaviour per Helm version.
>
> There is **no supported rollback to 0.9.x** - on 0.9.x these objects are hook resources and are absent from the release manifest, so a `helm rollback` deletes them and the Deployment cannot start. Roll forward rather than back.

## Uninstalling the Chart

To uninstall/delete the `<release_name>` deployment from the `<namespace>`:

```console
helm delete <release_name> -n <namespace>
```
The command removes all the resources associated with the chart and deletes the release.

## Running helm check

To render templates with provided values:

```console
helm template --values ./test/values.yaml ./charts/spartan
```
The command allows to prevalidate helm chart template before its deployment and executes helm lint and helm template commands

## Validating helm template

To run lint check.

```
helm lint
```

To test rendering chart templates locally.
```
helm template --dry-run --debug ./charts/spartan --generate-name

```

```
helm template <version>.tgz --namespace <namespace> -f "values.yaml" > template-file.yaml
```

- Example:

```
cd /charts/spartan/
helm package .
helm template spartan-0.1.0.tgz --namespace dev -f "values.yaml" > template-file.yaml

This command will gen template-file.yaml file at /charts/spartan/
```

## Deployment Annotations

The spartan chart supports adding custom annotations to deployments through the `deploymentAnnotations` configuration. This is useful for various integrations including monitoring, backup, and other tools.

### Basic Annotations

```yaml
deploymentAnnotations:
  "deployment.kubernetes.io/revision": "1"
  "monitoring.coreos.com/scrape": "true"
```

### Monitoring Annotations

```yaml
deploymentAnnotations:
  "prometheus.io/scrape": "true"
  "prometheus.io/port": "8080"
  "prometheus.io/path": "/metrics"
```

### Backup Annotations

```yaml
deploymentAnnotations:
  "backup.velero.io/backup-volumes": "data"
  "backup.velero.io/backup-volumes-excludes": "temp"
```

### Custom Annotations

```yaml
deploymentAnnotations:
  "custom.annotation/team": "platform"
  "custom.annotation/environment": "production"
  "custom.annotation/owner": "devops-team"
```

### Mixed Annotations

```yaml
deploymentAnnotations:
  "deployment.kubernetes.io/revision": "1"
  "monitoring.coreos.com/scrape": "true"
  "prometheus.io/scrape": "true"
  "prometheus.io/port": "8080"
  "custom.annotation/team": "platform"
  "backup.velero.io/backup-volumes": "data"
```

## Global Pod Labels

The spartan chart supports adding custom labels to every pod template it renders through the `podLabels` configuration. These labels are applied to application deployments, workers, cronjobs, and hooks without changing workload selectors.

```yaml
podLabels:
  team: platform
  environment: production
```

## Configuration

The following table lists the configurable parameters of the **spartan chart** and their default values.

| Parameter                                                                                                                                                         | Description                                                                                                                                        | Default      |
| ----------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------- | ------------ |
| affinity                                                                                                                                                          | Affinity settings for pod assignment                                                                                                               | {}           |
| appNameLabel                                                                                                                                                      | Used for app.kubernetes.io/name k8s resources label                                                                                                | {}           |
| autoscaling.enabled                                                                                                                                               | Enables Autoscaling                                                                                                                                | false        |
| autoscaling.behaviour                                                                                                                                             | Specifies separate scaling policies upon scale-up and scale-down behaviors                                                                         | {}           |
| autoscaling.maxReplicas                                                                                                                                           | Maximum amount of Replicas                                                                                                                         | 100          |
| autoscaling.metrics                                                                                                                                               | Specifies resource metrics utilization threshold                                                                                                   | []           |
| autoscaling.minReplicas                                                                                                                                           | Minimum amount of Replicas                                                                                                                         | 1            |
| autoscaling.targetCPUUtilizationPercentage                                                                                                                        | Target CPU Utilization in percentage                                                                                                               | null         |
| autoscaling.targetMemoryUtilizationPercentage                                                                                                                     | Target Memory Utilization in percentage                                                                                                            | null         |
| configMap.asFile.enabled                                                                                                                                          | Determines if the ConfigMap should be created from files                                                                                           | false        |
| configMap.asFile.data                                                                                                                                             | Specifies the data for the ConfigMap created from files                                                                                            | {}           |
| configMap.asFile.mountPath                                                                                                                                        | Specifies the path to mount files for the ConfigMap                                                                                                | {}           |
| configMap.asEnv.enabled                                                                                                                                           | Enables creating a ConfigMap from environment variables                                                                                            | false        |
| configMap.asEnv.data                                                                                                                                              | Specifies the data for the ConfigMap created from environment variables                                                                            | {}           |
| configMap.externalConfigMapEnv.enabled                                                                                                                            | Enables mapping an existing ConfigMap to environment variables                                                                                     | false        |
| configMap.externalConfigMapEnv.name                                                                                                                               | Specifies the name for the existing ConfigMap                                                                                                      | {}           |
| configMap.externalConfigMapFile.enabled                                                                                                                           | Determines if the files can be used from an existing ConfigMap                                                                                     | false        |
| configMap.externalConfigMapFile.name                                                                                                                              | Specifies the name for the existing ConfigMap containing from files                                                                                | {}           |
| configMap.externalConfigMapFile.mountPath                                                                                                                         | Specifies the path to mount files for the existing ConfigMap                                                                                       | {}           |
| containerPort                                                                                                                                                     | Service target Port                                                                                                                                | 8080         |
| containerName                                                                                                                                                     | Service container name                                                                                                                             | ""           |
| cronjobs                                                                                                                                                          | Specifies list of cronjobs                                                                                                                         | []           |
| cronjobs[].datadog.enabled                                                                                                                                        | Only `false` has an effect. Drops the sidecar named `cronjobs[].datadog.sidecarName` (even with top-level `datadog.enabled: false`) and, while top-level `datadog.enabled` is true, `shareProcessNamespace`, the agent wait, the `pkill` trap and the chart-injected `DD_*` env. `extraEnvs` and `set -o pipefail` stay| true         |
| cronjobs[].datadog.sidecarName                                                                                                                                    | Name of the agent sidecar that `cronjobs[].datadog.enabled: false` drops; must match a `sidecars[].name` exactly                                   | datadog-agent|
| datadog.enabled                                                                                                                                                   | Add default global environment variables for Datadog configuration (this attribute does not support Datadog configuration through Pod annotations) | false        |
| extraEnvs                                                                                                                                                         | Mapping of additional raw environment variables                                                                                                    | []           |
| fullnameOverride                                                                                                                                                  | String to fully override spartan.fullname template                                                                                                 | null         |
| gatewayApi.enabled                                                                                                                                                | Enables or disables the Gateway API integration                                                                                                    | false        |
| gatewayApi.gatewayName                                                                                                                                            | Specifies the name of the Gateway resource to be used or created                                                                                   | null         |
| gatewayApi.healthCheckPolicy                                                                                                                                      | Defines the health check policy settings for the Gateway                                                                                           | null         |
| gatewayApi.healthCheckPolicy.checkIntervalSec                                                                                                                     | Sets the interval (in seconds) between each health check                                                                                           | 10           |
| gatewayApi.healthCheckPolicy.config                                                                                                                               | Configuration settings for the health check policy                                                                                                 | null         |
| gatewayApi.healthCheckPolicy.healthyThreshold                                                                                                                     | Number of consecutive successful checks needed to mark the service as healthy                                                                      | 1            |
| gatewayApi.healthCheckPolicy.unhealthyThreshold                                                                                                                   | Number of consecutive failed checks before marking the service as unhealthy                                                                        | 3            |
| gatewayApi.healthCheckPolicy.timeoutSec                                                                                                                           | Timeout duration (in seconds) for each health check attempt                                                                                        | 6            |
| gatewayApi.httpRoute.hostnames                                                                                                                                    | Specifies the list of hostnames for HTTP routing                                                                                                   | null         |
| gatewayApi.httpRoute.rules                                                                                                                                        | Defines routing rules for the HTTP route                                                                                                           | null         |
| gatewayApi.namespace                                                                                                                                              | Namespace in which the Gateway API resources are deployed                                                                                          | null         |
| gcp.enabled                                                                                                                                                       | Enables GCP configurations                                                                                                                         | false        |
| [gcp.backendConfig](https://cloud.google.com/kubernetes-engine/docs/how-to/ingress-configuration#configuring_ingress_features_through_backendconfig_parameters)   | Specifies the configuration for backend configuration of ALB of GKE ingress                                                                        | {}           |
| [gcp.frontendConfig](https://cloud.google.com/kubernetes-engine/docs/how-to/ingress-configuration#configuring_ingress_features_through_frontendconfig_parameters) | Specifies the configuration for frontend configuration of ALB of GKE ingress                                                                       | {}           |
| [gcp.managedCertificate](https://cloud.google.com/kubernetes-engine/docs/how-to/managed-certs)                                                                    | Enable the managed certificate for TLS/SSL for GKE ingress ALB                                                                                     | {}           |
| hooks                                                                                                                                                             | Allows customization of various aspects of the Job                                                                                                 | {}           |
| hooks[].deletePolicy                                                                                                                                              | Optional Helm hook delete policy, for example `before-hook-creation` for Argo CD reruns                                                           | null         |
| image.repository                                                                                                                                                  | Container image repository                                                                                                                         | nginx        |
| image.tag                                                                                                                                                         | Container image tag                                                                                                                                | null         |
| image.pullPolicy                                                                                                                                                  | Container image pull policy                                                                                                                        | IfNotPresent |
| imagePullSecrets                                                                                                                                                  | Global Docker registry secret names as an array                                                                                                    | []           |
| ingress.enabled                                                                                                                                                   | Enable ingress controller resource                                                                                                                 | false        |
| ingress.className                                                                                                                                                 | Ingress class name (Kubernetes 1.18+)                                                                                                              | null         |
| ingress.hosts                                                                                                                                                     | Ingress resource hostnames                                                                                                                         | {}           |
| ingress.annotations                                                                                                                                               | Ingress annotations configuration                                                                                                                  | {}           |
| ingress.tls                                                                                                                                                       | Ingress TLS configuration                                                                                                                          | []           |
| livenessProbe                                                                                                                                                     | Liveness Probe initial delay and timeout                                                                                                           | {}           |
| nameOverride                                                                                                                                                      | String to partially override common.names.fullname template (will maintain the release name)                                                       | null         |
| nodeSelector                                                                                                                                                      | Node labels for pod assignment                                                                                                                     | {}           |
| pdb.enabled                                                                                                                                                       | Enable/disable a Pod Disruption Budget creation                                                                                                    | false        |
| pdb.minAvailable                                                                                                                                                  | Minimum number/percentage of pods that should remain scheduled                                                                                     | 1            |
| pdb.maxUnavailable                                                                                                                                                | Maximum number/percentage of pods that may be made unavailable                                                                                     | ""           |
| podAnnotations                                                                                                                                                    | Pods annotations                                                                                                                                   | {}           |
| podLabels                                                                                                                                                         | Global labels added to all pod templates                                                                                                           | {}           |
| podSecurityContext                                                                                                                                                | Custom pod security context for spartan pod                                                                                                        | {}           |
| [progressDeadlineSeconds](https://kubernetes.io/docs/concepts/workloads/controllers/deployment/#progress-deadline-seconds)                                        | Seconds a rollout may go without progress before ProgressDeadlineExceeded; unset keeps 600                                                         | null         |
| readinessProbe                                                                                                                                                    | Readiness Probe initial delay and timeout                                                                                                          | {}           |
| replicaCount                                                                                                                                                      | Number of replicas                                                                                                                                 | 1            |
| resources                                                                                                                                                         | Server resource requests and limits                                                                                                                | {}           |
| secret.asFile.enabled                                                                                                                                             | Determines if the Secret should be created from files                                                                                              | false        |
| secret.asFile.data                                                                                                                                                | Specifies the data for the Secret created from files                                                                                               | {}           |
| secret.asEnv.enabled                                                                                                                                              | Enables creating a Secret from environment variables                                                                                               | false        |
| secret.asEnv.data                                                                                                                                                 | Specifies the data for the Secret created from environment variables                                                                               | {}           |
| secret.externalSecretFile.enabled                                                                                                                                 | Determines if the files can be used from an existing Secret                                                                                        | false        |
| secret.externalSecretFile.name                                                                                                                                    | Specifies the name for the existing Secret containing from files                                                                                   | {}           |
| secret.externalSecretFile.mountPath                                                                                                                               | Specifies the path to mount files for the existing Secret                                                                                          | {}           |
| secret.externalSecretEnv.enabled                                                                                                                                  | Enables mapping an existing Secret to environment variables                                                                                        | false        |
| secret.externalSecretEnv.name                                                                                                                                     | Specifies the name of the existing Secret                                                                                                          | {}           |
| securityContext                                                                                                                                                   | Custom security context for spartan container                                                                                                      | {}           |
| service.annotations                                                                                                                                               | Specifies service annotations                                                                                                                      | {}           |
| service.port                                                                                                                                                      | Name for service port                                                                                                                              | 80           |
| service.type                                                                                                                                                      | ClusterIP, NodePort, or LoadBalancer                                                                                                               | ClusterIP    |
| service.name                                                                                                                                                      | Service name                                                                                                                                       | http         |
| service.protocol                                                                                                                                                  | Service protocol                                                                                                                                   | tcp          |
| serviceAccount.create                                                                                                                                             | Specifies whether a service account should be created                                                                                              | false        |
| serviceAccount.annotations                                                                                                                                        | Annotations to add to the service account                                                                                                          | {}           |
| serviceAccount.name                                                                                                                                               | The name of the service account to use                                                                                                             | null         |
| observability.logs.fileSidecar.enabled                                                                                                                            | Adds an Alloy native sidecar that tails the app log files into Loki (Fargate)                                                                      | false        |
| observability.logs.fileSidecar.cluster                                                                                                                            | Cluster label on every line; required when enabled                                                                                                 | ""           |
| observability.logs.fileSidecar.serviceName                                                                                                                        | service_name label on every line, workers included; empty uses the app.kubernetes.io/name pod label                                                | ""           |
| observability.logs.fileSidecar.path                                                                                                                               | Directory the app writes logs to; reuses a sidecar sharing it                                                                                      | /var/log/application|
| observability.logs.fileSidecar.glob                                                                                                                               | File in path to tail; keep it off rotated names                                                                                                    | app.log      |
| observability.logs.fileSidecar.lokiUrl                                                                                                                            | Loki push endpoint                                                                                                                                 | http://loki.monitoring.svc.cluster.local:3100/loki/api/v1/push|
| observability.logs.fileSidecar.tenantId                                                                                                                           | X-Scope-OrgID for a Loki with auth_enabled; empty sends none                                                                                       | ""           |
| observability.logs.fileSidecar.drainSeconds                                                                                                                       | preStop delay so the last lines are pushed; counts against the grace period                                                                        | 5            |
| observability.logs.fileSidecar.securityContext                                                                                                                    | Sidecar securityContext; add runAsNonRoot/runAsUser for restricted PSA                                                                             | locked down  |
| sidecars                                                                                                                                                          | Enables sidecars containers to run specific tasks and mounting shared volumes                                                                      | {}           |
| startupProbe                                                                                                                                                      | Startup Probe initial delay and timeout                                                                                                            | {}           |
| workers                                                                                                                                                           | Enables users to deploy scalable and customizable worker components                                                                                | []           |
| testConnections.enabled                                                                                                                                           | Enables test connections                                                                                                                           | false        |
| tolerations                                                                                                                                                       | Toleration labels for pod assignment                                                                                                               | []           |
| [updateStrategy](https://kubernetes.io/docs/concepts/workloads/controllers/deployment/#strategy)                                                                  | Specifies the configuration for deployment strategy                                                                                                | {}           |
| vpa.enabled                                                                                                                                                       | Specifies whether a vertical pod autoscaling should be created                                                                                     | false        |
| vpa.updateMode                                                                                                                                                    | Specifies whether recommended updates are applied when a Pod is started and whether                                                                | "Auto"       |
| persistentVolumeClaims                                                                                                                                            | Specifies list of PersistenVolumeClaims to be created                                                                                              | []           |
| command.shell                                                                                                                                                     | Use custom shell to run command                                                                                                                    | /bin/sh      |
| command.command                                                                                                                                                   | Override the default command of Dockerfile                                                                                                         | null         |

### Hook Delete Policy

Use `hooks[].deletePolicy` for named hooks that must rerun on every Argo CD sync. For migration hooks, set `before-hook-creation` so Argo CD recreates the Job before each sync instead of leaving the previous named Job in place.

### Hook-scoped ConfigMaps and Secrets

When `hooks` is non-empty and any of the `asFile` / `asEnv` flags is enabled, the chart renders each
object **twice**: a permanent copy that the Deployment mounts, and a disposable twin that the hook
Job mounts.

| Object | Rendered name | Annotations | Mounted by |
|---|---|---|---|
| permanent | `<fullname>-cm-as-file`, `-cm-as-env`, `-secret-as-file`, `-secret-as-env` | none | Deployment, worker, cronjob |
| hook twin | the same names with a `-hook` suffix | `helm.sh/hook`, `hook-weight`, `hook-delete-policy: before-hook-creation` | the hook Job and any log-collector sidecar attached to it |

A hook resource is transient and a Deployment is permanent, so a Deployment must never mount one:
once the hook phase collects the object, no new pod can start and the pod stays in `FailedMount`.
Splitting the two keeps the Deployment's mount always satisfiable while the hook still gets values
during `pre-install`, before the main manifest exists.

Notes:

- Twins render only when at least one `hooks` entry has `commands`, matching the condition that
  renders the Job itself. A release with no hooks, or with no `asFile` / `asEnv` flag, renders no
  twins and is unaffected.
- Twins carry `hook-weight` of the lowest hook weight minus one, so they are always created before
  the earliest Job that mounts them.
- A hook Job's volume keeps its ordinary pod-local name and takes its content from the twin, so a
  log collector sharing the pod mounts the same volume name in either context.
- `helm.sh/resource-policy: keep` is deliberately absent from the twins. They are meant to be
  replaced on each hook phase; the permanent copies are what persists.
- A twin is replaced on each hook phase but is never deleted, and `helm uninstall` does not remove hook resources. A secret twin therefore outlives the Job and survives decommission holding a copy of the credential, and it stops being refreshed if `hooks` is later emptied. Remove the `-hook` objects by hand when decommissioning a release or dropping hooks from it.
