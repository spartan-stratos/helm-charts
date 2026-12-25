FROM --platform=$BUILDPLATFORM gradle:8.14.3-jdk17@sha256:ce50078d456e497bc86b76d386503e84aa45416d85069ad66bc072bf07566b25 AS build
WORKDIR /workspace
COPY --chown=gradle:gradle . .
RUN gradle --no-daemon test --tests 'io.spartan.otel.micronaut.RouteLabelTest' build

FROM busybox:1.37.0-musl@sha256:ab3c17bffe320906cb217e1ef8d840a2c188a4a133b53216f6f10acb6360981d
COPY --from=build --chmod=0755 /workspace/build/libs/micronaut-route-extension.jar /extensions/micronaut-route-extension.jar
USER 10001:10001
CMD ["/bin/cp", "--help"]
