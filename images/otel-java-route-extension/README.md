# Java route extension

Adds the matched Micronaut route template to OpenTelemetry HTTP server telemetry, including
the `http_route` label on HTTP metrics. Route templates avoid labeling individual resource ids.
Adding `http_route` adds one series set per route, increasing metric cardinality.
From 0.1.1, requests whose body arrives in later packets are labeled too.

Tested with Java agents 2.22.0 and 2.31.1 and Micronaut 4.6.3 and 4.10.7, across all four combinations.
The image build runs the extension tests before packaging the jar in `/extensions`.

Configure the OpenTelemetry operator Instrumentation, replacing the placeholder with the
published image digest:

```yaml
spec:
  java:
    image: ghcr.io/open-telemetry/opentelemetry-operator/autoinstrumentation-java:2.31.1
    extensions:
      - image: ghcr.io/<owner>/<repo>/otel-java-route-extension@sha256:<64-hex-digest>
        dir: /extensions
```

`spec.java.extensions` overrides `OTEL_JAVAAGENT_EXTENSIONS` set on the pod. A workload with its
own extension must not use this setting. The `lgtm-tenant-client` chart exposes it as `javaExtensions`.
Recreate workload pods after changing the Instrumentation so injection picks up the setting.

Set `OTEL_INSTRUMENTATION_MICRONAUT_ROUTE_ENABLED=false` on the workload to turn off the route
instrumentation. For rollback, restore the previous Instrumentation extension setting and
recreate the pods.
