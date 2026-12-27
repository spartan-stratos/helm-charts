package io.spartan.otel.micronaut.testapp;

import io.micronaut.core.annotation.Nullable;
import io.micronaut.http.MediaType;
import io.micronaut.http.annotation.Controller;
import io.micronaut.http.annotation.Get;
import io.micronaut.http.annotation.Body;
import io.micronaut.http.annotation.Post;
import io.opentelemetry.api.trace.Span;
import java.util.Map;
import java.util.concurrent.CompletableFuture;

@Controller
public class RoutesController {
    @Post(value = "/echo/{id}", produces = MediaType.TEXT_PLAIN)
    public String echo(String id, @Body Map<String, Object> body) {
        return Boolean.toString(Span.current().getSpanContext().isValid());
    }

    @Get(value = "/ping", produces = MediaType.TEXT_PLAIN)
    public String ping() {
        return "ok";
    }

    @Get(value = "/items/{id}", produces = MediaType.TEXT_PLAIN)
    public String item(String id) {
        return id;
    }

    @Get(value = "/search/{kind}{?page}", produces = MediaType.TEXT_PLAIN)
    public String search(String kind, @Nullable Integer page) {
        return kind;
    }

    @Get(value = "/async/{id}", produces = MediaType.TEXT_PLAIN)
    public CompletableFuture<String> async(String id) {
        return CompletableFuture.supplyAsync(() -> id);
    }

    @Get(value = "/failure/{id}", produces = MediaType.TEXT_PLAIN)
    public String failure(String id) {
        throw new IllegalStateException("test failure");
    }
}
