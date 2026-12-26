package io.spartan.otel.micronaut;

import static org.junit.jupiter.api.Assertions.assertEquals;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardOpenOption;
import java.time.Duration;
import java.util.List;
import java.util.stream.Stream;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.Arguments;
import org.junit.jupiter.params.provider.MethodSource;

class SplitBodyRouteTest {
    private static final Path MATRIX = Path.of("build", "split-body-matrix.txt");
    private static final int REQUESTS = 20;

    @BeforeAll
    static void resetMatrix() throws IOException {
        Files.createDirectories(MATRIX.getParent());
        Files.writeString(MATRIX, "", StandardOpenOption.CREATE, StandardOpenOption.TRUNCATE_EXISTING);
    }

    static Stream<Arguments> cells() {
        return RouteLabelTest.agentVersions().flatMap(agent -> Stream.of(
                System.getProperty("otel.test.micronautVersions").split(","))
                .flatMap(micronaut -> Stream.of(false, true)
                        .flatMap(disabled -> Stream.of("joined", "split", "partial")
                                .map(mode -> Arguments.of(agent, micronaut, disabled, mode)))));
    }

    @ParameterizedTest(name = "agent {0}, Micronaut {1}, disabled {2}, mode {3}")
    @MethodSource("cells")
    void measure(String agent, String micronaut, boolean disabled, String mode) throws Exception {
        try (RouteLabelTest.Child app = RouteLabelTest.start(
                agent, micronaut, disabled, "split-body-" + mode)) {
            int ok = 0;
            int valid = 0;
            for (int i = 0; i < REQUESTS; i++) {
                Response response = post(app.port(), i, mode);
                if (response.status() == 200) {
                    ok++;
                }
                if (response.body().equals("true")) {
                    valid++;
                }
            }
            List<String> posts = List.of();
            long deadline = System.nanoTime() + Duration.ofSeconds(30).toNanos();
            do {
                posts = RouteLabelTest.awaitMetrics(app, 200).stream()
                        .filter(line -> line.contains("http_request_method=\"POST\""))
                        .toList();
                if (posts.stream().mapToDouble(RouteLabelTest::value).sum() >= REQUESTS) {
                    break;
                }
                Thread.sleep(250);
            } while (System.nanoTime() < deadline);
            double routed = posts.stream().filter(line -> line.contains("http_route=\"/echo/{id}\""))
                    .mapToDouble(RouteLabelTest::value).sum();
            double missing = posts.stream().filter(line -> !line.contains("http_route="))
                    .mapToDouble(RouteLabelTest::value).sum();
            Files.writeString(MATRIX, String.join(",", agent, micronaut, disabled ? "disabled" : "enabled",
                    mode, Integer.toString(REQUESTS), Integer.toString(ok), Integer.toString(valid),
                    Double.toString(routed), Double.toString(missing)) + System.lineSeparator(),
                    StandardOpenOption.APPEND);
            assertEquals(REQUESTS, ok);
            assertEquals((double) REQUESTS, routed + missing, posts.toString());
            assertEquals(REQUESTS, valid);
            assertEquals(disabled ? 0.0 : (double) REQUESTS, routed, posts.toString());
        }
    }

    static Stream<Arguments> versions() {
        return RouteLabelTest.versions();
    }

    @ParameterizedTest(name = "keep-alive: agent {0}, Micronaut {1}")
    @MethodSource("versions")
    void keepAliveRoutesStayWithTheirRequests(String agent, String micronaut) throws Exception {
        try (RouteLabelTest.Child app = RouteLabelTest.start(agent, micronaut, false, "keep-alive");
                Socket socket = connect(app.port())) {
            writePost(socket, app.port(), 1, "split", false);
            assertEquals(new Response(200, "true"), readResponse(socket.getInputStream()));
            socket.getOutputStream().write(getRequest(app.port(), "/items/2", false));
            socket.getOutputStream().flush();
            assertEquals(200, readResponse(socket.getInputStream()).status());
            writePost(socket, app.port(), 3, "split", false);
            assertEquals(new Response(200, "true"), readResponse(socket.getInputStream()));
            socket.getOutputStream().write(getRequest(app.port(), "/unmatched-1", true));
            socket.getOutputStream().flush();
            assertEquals(404, readResponse(socket.getInputStream()).status());
            List<String> lines = awaitRoutes(app, 2, 1, 0, 404);
            assertEquals(2.0, routeCount(lines, "/echo/{id}"), lines.toString());
            assertEquals(1.0, routeCount(lines, "/items/{id}"), lines.toString());
            List<String> missing = lines.stream()
                    .filter(line -> line.contains("http_response_status_code=\"404\"")).toList();
            assertEquals(1.0, missing.stream().mapToDouble(RouteLabelTest::value).sum(), lines.toString());
            assertEquals(0, missing.stream().filter(line -> line.contains("http_route=")).count(), lines.toString());
        }
    }

    @ParameterizedTest(name = "pipelined: agent {0}, Micronaut {1}")
    @MethodSource("versions")
    void pipelinedRequestsHaveSeparateRoutes(String agent, String micronaut) throws Exception {
        try (RouteLabelTest.Child app = RouteLabelTest.start(agent, micronaut, false, "pipelined");
                Socket socket = connect(app.port())) {
            ByteArrayOutputStream requests = new ByteArrayOutputStream();
            requests.write(getRequest(app.port(), "/items/1", false));
            requests.write(getRequest(app.port(), "/async/2", true));
            socket.getOutputStream().write(requests.toByteArray());
            socket.getOutputStream().flush();
            assertEquals(200, readResponse(socket.getInputStream()).status());
            assertEquals(200, readResponse(socket.getInputStream()).status());
            List<String> lines = awaitRoutes(app, 0, 1, 1, 200);
            assertEquals(1.0, routeCount(lines, "/items/{id}"), lines.toString());
            assertEquals(1.0, routeCount(lines, "/async/{id}"), lines.toString());
        }
    }

    private static List<String> awaitRoutes(RouteLabelTest.Child app, int echoes, int items,
            int async, int status) throws Exception {
        List<String> lines;
        long deadline = System.nanoTime() + Duration.ofSeconds(30).toNanos();
        do {
            lines = RouteLabelTest.awaitMetrics(app, status);
            if (routeCount(lines, "/echo/{id}") >= echoes
                    && routeCount(lines, "/items/{id}") >= items
                    && routeCount(lines, "/async/{id}") >= async) {
                return lines;
            }
            Thread.sleep(250);
        } while (System.nanoTime() < deadline);
        return lines;
    }

    private static double routeCount(List<String> lines, String route) {
        return lines.stream().filter(line -> line.contains("http_route=\"" + route + "\""))
                .mapToDouble(RouteLabelTest::value).sum();
    }

    private static Response post(int port, int id, String mode) throws Exception {
        try (Socket socket = connect(port)) {
            writePost(socket, port, id, mode, true);
            return readResponse(socket.getInputStream());
        }
    }

    private static Socket connect(int port) throws IOException {
        Socket socket = new Socket();
        try {
            socket.setTcpNoDelay(true);
            socket.connect(new InetSocketAddress("127.0.0.1", port), 3000);
            socket.setSoTimeout(10000);
            return socket;
        } catch (IOException error) {
            socket.close();
            throw error;
        }
    }

    private static byte[] getRequest(int port, String path, boolean close) {
        return ("GET " + path + " HTTP/1.1\r\nHost: 127.0.0.1:" + port
                + "\r\nConnection: " + (close ? "close" : "keep-alive") + "\r\n\r\n")
                .getBytes(StandardCharsets.US_ASCII);
    }

    private static void writePost(Socket socket, int port, int id, String mode, boolean close) throws Exception {
        byte[] body = "{\"message\":\"split body experiment\"}".getBytes(StandardCharsets.UTF_8);
        byte[] headers = ("POST /echo/" + id + " HTTP/1.1\r\nHost: 127.0.0.1:" + port
                + "\r\nContent-Type: application/json\r\nContent-Length: " + body.length
                + "\r\nConnection: " + (close ? "close" : "keep-alive") + "\r\n\r\n")
                .getBytes(StandardCharsets.US_ASCII);
        int first = mode.equals("joined") ? body.length : mode.equals("partial") ? body.length / 2 : 0;
        ByteArrayOutputStream initial = new ByteArrayOutputStream();
        initial.write(headers);
        initial.write(body, 0, first);
        socket.getOutputStream().write(initial.toByteArray());
        socket.getOutputStream().flush();
        if (first < body.length) {
            Thread.sleep(100);
            socket.getOutputStream().write(body, first, body.length - first);
            socket.getOutputStream().flush();
        }
    }

    private static Response readResponse(InputStream input) throws IOException {
        int status = Integer.parseInt(readLine(input).split(" ", 3)[1]);
        int length = -1;
        boolean chunked = false;
        String header;
        while (!(header = readLine(input)).isEmpty()) {
            int colon = header.indexOf(':');
            if (colon < 0) {
                throw new IOException("Invalid HTTP header: " + header);
            }
            String name = header.substring(0, colon);
            String value = header.substring(colon + 1).trim();
            if (name.equalsIgnoreCase("Content-Length")) {
                length = Integer.parseInt(value);
            } else if (name.equalsIgnoreCase("Transfer-Encoding")) {
                chunked = value.equalsIgnoreCase("chunked");
            }
        }
        ByteArrayOutputStream body = new ByteArrayOutputStream();
        if (chunked) {
            while (true) {
                int size = Integer.parseInt(readLine(input).split(";", 2)[0], 16);
                if (size == 0) {
                    while (!readLine(input).isEmpty()) {
                    }
                    break;
                }
                body.write(readExactly(input, size));
                if (!readLine(input).isEmpty()) {
                    throw new IOException("Invalid chunk delimiter");
                }
            }
        } else if (length >= 0) {
            body.write(readExactly(input, length));
        } else {
            throw new IOException("Response has no body framing");
        }
        return new Response(status, body.toString(StandardCharsets.UTF_8));
    }

    private static byte[] readExactly(InputStream input, int length) throws IOException {
        byte[] bytes = input.readNBytes(length);
        if (bytes.length != length) {
            throw new IOException("Incomplete HTTP body");
        }
        return bytes;
    }

    private static String readLine(InputStream input) throws IOException {
        ByteArrayOutputStream line = new ByteArrayOutputStream();
        int next;
        while ((next = input.read()) != -1) {
            if (next == '\r') {
                if (input.read() != '\n') {
                    throw new IOException("Invalid HTTP line ending");
                }
                return line.toString(StandardCharsets.US_ASCII);
            }
            line.write(next);
        }
        throw new IOException("Incomplete HTTP line");
    }

    private record Response(int status, String body) {}
}
