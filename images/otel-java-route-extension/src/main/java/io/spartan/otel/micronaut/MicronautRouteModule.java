package io.spartan.otel.micronaut;

import io.opentelemetry.javaagent.extension.instrumentation.InstrumentationModule;
import io.opentelemetry.javaagent.extension.instrumentation.TypeInstrumentation;
import java.util.List;

public class MicronautRouteModule extends InstrumentationModule {
    public MicronautRouteModule() {
        super("micronaut-route");
    }

    @Override
    public List<TypeInstrumentation> typeInstrumentations() {
        return List.of(new RouteExecutorInstrumentation(), new RequestContextInstrumentation());
    }

    @Override
    public List<String> getAdditionalHelperClassNames() {
        return List.of("io.spartan.otel.micronaut.RequestContext");
    }
}
