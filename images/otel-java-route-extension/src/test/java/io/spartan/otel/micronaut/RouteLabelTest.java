package io.spartan.otel.micronaut;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import com.sun.net.httpserver.HttpServer;
import java.io.IOException;
import java.net.InetSocketAddress;
import java.net.ServerSocket;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.List;
import java.util.Map;
import java.util.concurrent.TimeUnit;
import java.util.stream.Stream;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.Arguments;
import org.junit.jupiter.params.provider.MethodSource;

class RouteLabelTest {
    private static final String METRIC = "http_server_request_duration_seconds_count";
    private static final HttpClient CLIENT = HttpClient.newBuilder()
            .connectTimeout(Duration.ofSeconds(3)).build();

    static Stream<Arguments> versions() {
        return agentVersions().flatMap(agent -> Stream.of(
                System.getProperty("otel.test.micronautVersions").split(","))
                .map(micronaut -> Arguments.of(agent, micronaut)));
    }

    static Stream<String> agentVersions() {
        return Stream.of(System.getProperty("otel.test.agentVersions").split(","));
    }

    @ParameterizedTest(name = "agent {0}, Micronaut {1}")
    @MethodSource("versions")
    void routesHaveBoundedLabels(String agent, String micronaut) throws Exception {
        try (Child app = start(agent, micronaut, false)) {
            assertEquals(200, get(app.port, "/items/1"));
            assertEquals(200, get(app.port, "/items/2"));
            assertEquals(200, get(app.port, "/async/7"));
            assertEquals(200, get(app.port, "/search/books?page=2"));
            assertEquals(200, get(app.port, "/ping"));
            assertEquals(200, get(app.port, "/health"));
            assertEquals(200, get(app.port, "/health/liveness"));
            assertEquals(404, get(app.port, "/unmatched-987"));
            assertEquals(500, get(app.port, "/failure/9"));
            List<String> lines = awaitMetrics(app, 200, 404, 500);
            List<String> items = route(lines, "/items/{id}");
            assertEquals(1, items.size(), lines.toString());
            assertEquals(2.0, value(items.get(0)), lines.toString());
            assertFalse(route(lines, "/async/{id}").isEmpty(), lines.toString());
            assertFalse(route(lines, "/search/{kind}").isEmpty(), lines.toString());
            assertFalse(route(lines, "/ping").isEmpty(), lines.toString());
            List<String> health = lines.stream().filter(l -> l.contains("http_route=\"/health")).toList();
            assertTrue(health.stream().allMatch(l -> l.matches(".*http_route=\"/health[^\"]*\".*")));
            assertEquals(2.0, health.stream().mapToDouble(RouteLabelTest::value).sum(), lines.toString());
            List<String> missing = status(lines, 404);
            assertFalse(missing.isEmpty(), lines.toString());
            assertTrue(missing.stream().noneMatch(l -> l.contains("http_route=")), lines.toString());
            assertTrue(lines.stream().noneMatch(l -> l.matches(
                    ".*http_route=\"[^\"]*(unmatched-987|items/[12]|async/7|failure/9)[^\"]*\".*")), lines.toString());
            assertFalse(route(status(lines, 500), "/failure/{id}").isEmpty(), lines.toString());
        }
    }

    @ParameterizedTest(name = "disabled: agent {0}, Micronaut {1}")
    @MethodSource("versions")
    void moduleCanBeDisabled(String agent, String micronaut) throws Exception {
        try (Child app = start(agent, micronaut, true)) {
            assertEquals(200, get(app.port, "/items/1"));
            List<String> lines = awaitMetrics(app, 200);
            assertFalse(lines.isEmpty());
            assertTrue(lines.stream().noneMatch(l -> l.contains("http_route=")), lines.toString());
        }
    }

    @ParameterizedTest(name = "without Micronaut: agent {0}")
    @MethodSource("agentVersions")
    void absentMicronautDoesNotBreakAgent(String agent) throws Exception {
        try (Child app = start(agent, null, false)) {
            assertEquals(200, get(app.port, "/ping"));
            assertFalse(awaitMetrics(app, 200).isEmpty());
        }
    }

    static Child start(String agent, String micronaut, boolean disabled) throws Exception {
        return start(agent, micronaut, disabled, "route-label");
    }

    static Child start(String agent, String micronaut, boolean disabled, String logPrefix) throws Exception {
        int port = freePort();
        int metricsPort = freePort();
        while (metricsPort == port) {
            metricsPort = freePort();
        }
        String variant = agent + "-" + micronaut + "-" + disabled;
        Path log = Path.of("build", logPrefix + "-child-" + variant + ".log");
        Files.createDirectories(log.getParent());
        boolean plain = micronaut == null;
        String classpath = System.getProperty(plain ? "otel.test.plainClasspath" : "otel.test.appClasspath." + micronaut);
        if (plain) {
            assertFalse(classpath.contains("micronaut-http"), "Fallback classpath must exclude Micronaut");
        }
        ProcessBuilder builder = new ProcessBuilder(
                Path.of(System.getProperty("java.home"), "bin", "java").toString(),
                "-Xmx256m", "-javaagent:" + System.getProperty("otel.test.agentJar." + agent),
                "-cp", classpath,
                plain ? PlainApplication.class.getName() : "io.spartan.otel.micronaut.testapp.Application");
        Map<String, String> env = builder.environment();
        env.keySet().removeIf(key -> key.startsWith("OTEL_") || key.startsWith("MICRONAUT_")
                || key.equals("JAVA_TOOL_OPTIONS") || key.equals("JDK_JAVA_OPTIONS") || key.equals("_JAVA_OPTIONS"));
        env.put("OTEL_JAVAAGENT_EXTENSIONS", System.getProperty("otel.test.extensionJar"));
        env.put("OTEL_INSTRUMENTATION_MICRONAUT_ROUTE_ENABLED", Boolean.toString(!disabled));
        env.put("OTEL_METRICS_EXPORTER", "prometheus");
        env.put("OTEL_EXPORTER_PROMETHEUS_HOST", "127.0.0.1");
        env.put("OTEL_EXPORTER_PROMETHEUS_PORT", Integer.toString(metricsPort));
        env.put("OTEL_TRACES_EXPORTER", "none");
        env.put("OTEL_LOGS_EXPORTER", "none");
        env.put("OTEL_SERVICE_NAME", "route-test");
        env.put("MICRONAUT_SERVER_PORT", Integer.toString(port));
        env.put("TEST_SERVER_PORT", Integer.toString(port));
        builder.redirectErrorStream(true).redirectOutput(log.toFile());
        Child child = new Child(builder.start(), port, metricsPort, log);
        try {
            long deadline = System.nanoTime() + Duration.ofSeconds(90).toNanos();
            while (System.nanoTime() < deadline) {
                child.requireAlive();
                try {
                    if (get(port, "/ping") == 200) {
                        return child;
                    }
                } catch (IOException ignored) {
                }
                Thread.sleep(250);
            }
            throw new AssertionError("App did not start: " + Files.readString(log));
        } catch (Exception | AssertionError error) {
            child.close();
            throw error;
        }
    }

    static List<String> awaitMetrics(Child child, int... statuses) throws Exception {
        List<String> lines = List.of();
        long deadline = System.nanoTime() + Duration.ofSeconds(30).toNanos();
        while (System.nanoTime() < deadline) {
            child.requireAlive();
            try {
                String body = CLIENT.send(HttpRequest.newBuilder(
                                URI.create("http://127.0.0.1:" + child.metricsPort + "/metrics"))
                        .timeout(Duration.ofSeconds(3)).build(), HttpResponse.BodyHandlers.ofString()).body();
                lines = body.lines().filter(l -> l.startsWith(METRIC + "{")).toList();
                boolean complete = true;
                for (int code : statuses) {
                    complete &= !status(lines, code).isEmpty();
                }
                if (complete) {
                    return lines;
                }
            } catch (IOException ignored) {
            }
            Thread.sleep(250);
        }
        throw new AssertionError("Missing HTTP metrics: " + lines + "\n" + Files.readString(child.log));
    }

    private static List<String> route(List<String> lines, String route) {
        return lines.stream().filter(l -> l.contains("http_route=\"" + route + "\"")).toList();
    }

    private static List<String> status(List<String> lines, int code) {
        return lines.stream().filter(l -> l.contains("http_response_status_code=\"" + code + "\"")).toList();
    }

    static double value(String line) {
        return Double.parseDouble(line.substring(line.lastIndexOf('}') + 1).trim().split("\\s+")[0]);
    }

    private static int get(int port, String path) throws Exception {
        return CLIENT.send(HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + port + path))
                .timeout(Duration.ofSeconds(5)).build(), HttpResponse.BodyHandlers.discarding()).statusCode();
    }

    private static int freePort() throws IOException {
        try (ServerSocket socket = new ServerSocket(0)) {
            return socket.getLocalPort();
        }
    }

    record Child(Process process, int port, int metricsPort, Path log) implements AutoCloseable {
        void requireAlive() throws IOException {
            assertTrue(process.isAlive(), () -> "Child exited; see " + log);
        }

        @Override
        public void close() throws InterruptedException {
            process.destroy();
            if (!process.waitFor(10, TimeUnit.SECONDS)) {
                process.destroyForcibly().waitFor();
            }
        }
    }

    public static class PlainApplication {
        public static void main(String[] args) throws IOException {
            HttpServer server = HttpServer.create(new InetSocketAddress("127.0.0.1",
                    Integer.parseInt(System.getenv("TEST_SERVER_PORT"))), 0);
            server.createContext("/ping", exchange -> {
                byte[] body = "ok".getBytes(StandardCharsets.UTF_8);
                exchange.sendResponseHeaders(200, body.length);
                try (var output = exchange.getResponseBody()) {
                    output.write(body);
                }
                exchange.close();
            });
            server.start();
        }
    }
}
