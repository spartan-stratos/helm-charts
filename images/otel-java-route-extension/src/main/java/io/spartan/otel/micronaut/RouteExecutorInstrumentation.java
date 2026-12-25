package io.spartan.otel.micronaut;

import static net.bytebuddy.matcher.ElementMatchers.named;
import static net.bytebuddy.matcher.ElementMatchers.takesArguments;

import io.micronaut.web.router.UriRouteMatch;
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
        public static void onExit(@Advice.Return UriRouteMatch<?, ?> match) {
            if (match != null) {
                HttpServerRoute.update(Context.current(), HttpServerRouteSource.CONTROLLER,
                        match.getRouteInfo().getUriMatchTemplate().toPathString());
            }
        }
    }
}
