FROM --platform=$BUILDPLATFORM gradle:8.14.3-jdk17 AS build
WORKDIR /workspace
COPY --chown=gradle:gradle . .
RUN gradle --no-daemon test --tests 'io.spartan.otel.micronaut.RouteLabelTest' build

FROM busybox:1.37.0-musl
COPY --from=build --chmod=0444 /workspace/build/libs/micronaut-route-extension.jar /extensions/micronaut-route-extension.jar
USER 10001:10001
CMD ["/bin/cp", "--help"]
