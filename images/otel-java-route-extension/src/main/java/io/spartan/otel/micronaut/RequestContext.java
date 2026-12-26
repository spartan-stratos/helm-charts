package io.spartan.otel.micronaut;

import io.netty.util.AttributeKey;
import io.opentelemetry.context.Context;

public final class RequestContext {
    public static final AttributeKey<Context> KEY =
            AttributeKey.valueOf("io.spartan.otel.micronaut.request-context");

    private RequestContext() {}
}
