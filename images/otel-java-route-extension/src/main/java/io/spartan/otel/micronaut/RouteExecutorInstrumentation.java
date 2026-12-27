package io.spartan.otel.micronaut;

import static net.bytebuddy.matcher.ElementMatchers.named;
import static net.bytebuddy.matcher.ElementMatchers.takesArguments;

import io.micronaut.http.server.netty.NettyHttpRequest;
import io.micronaut.web.router.UriRouteMatch;
import io.opentelemetry.api.trace.Span;
import io.opentelemetry.context.Context;
import io.opentelemetry.instrumentation.api.semconv.http.HttpServerRoute;
import io.opentelemetry.instrumentation.api.semconv.http.HttpServerRouteSource;
import io.opentelemetry.javaagent.extension.instrumentation.TypeInstrumentation;
import io.opentelemetry.javaagent.extension.instrumentation.TypeTransformer;
import net.bytebuddy.asm.Advice;
import net.bytebuddy.description.type.TypeDescription;
import net.bytebuddy.matcher.ElementMatcher;

public class RouteExecutorInstrumentation implements TypeInstrumentation {
    @Override
    public ElementMatcher<TypeDescription> typeMatcher() {
        return named("io.micronaut.http.server.RouteExecutor");
    }

    @Override
    public void transform(TypeTransformer transformer) {
        transformer.applyAdviceToMethod(
                named("findRouteMatch").and(takesArguments(1)),
                getClass().getName() + "$FindRouteMatchAdvice");
    }

    public static class FindRouteMatchAdvice {
        @Advice.OnMethodExit(suppress = Throwable.class)
        public static void onExit(@Advice.Argument(0) Object request,
                @Advice.Return UriRouteMatch<?, ?> match) {
            Context context = Context.current();
            if (!Span.fromContext(context).getSpanContext().isValid()
                    && request instanceof NettyHttpRequest<?> nettyRequest) {
                context = nettyRequest.getChannelHandlerContext().channel()
                        .attr(RequestContext.KEY).getAndSet(null);
            }
            if (match != null && context != null && Span.fromContext(context).getSpanContext().isValid()) {
                HttpServerRoute.update(context, HttpServerRouteSource.CONTROLLER,
                        match.getRouteInfo().getUriMatchTemplate().toPathString());
            }
        }
    }
}
