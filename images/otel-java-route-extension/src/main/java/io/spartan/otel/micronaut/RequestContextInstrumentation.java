package io.spartan.otel.micronaut;

import static net.bytebuddy.matcher.ElementMatchers.isPublic;
import static net.bytebuddy.matcher.ElementMatchers.named;
import static net.bytebuddy.matcher.ElementMatchers.takesArgument;
import static net.bytebuddy.matcher.ElementMatchers.takesArguments;

import io.netty.channel.ChannelHandlerContext;
import io.netty.handler.codec.http.HttpRequest;
import io.opentelemetry.api.trace.Span;
import io.opentelemetry.context.Context;
import io.opentelemetry.javaagent.extension.instrumentation.TypeInstrumentation;
import io.opentelemetry.javaagent.extension.instrumentation.TypeTransformer;
import net.bytebuddy.asm.Advice;
import net.bytebuddy.description.type.TypeDescription;
import net.bytebuddy.matcher.ElementMatcher;

public class RequestContextInstrumentation implements TypeInstrumentation {
    @Override
    public ElementMatcher<TypeDescription> typeMatcher() {
        return named("io.micronaut.http.server.netty.handler.PipeliningServerHandler");
    }

    @Override
    public void transform(TypeTransformer transformer) {
        transformer.applyAdviceToMethod(
                isPublic().and(named("channelRead"))
                        .and(takesArguments(2))
                        .and(takesArgument(0, named("io.netty.channel.ChannelHandlerContext")))
                        .and(takesArgument(1, named("java.lang.Object"))),
                getClass().getName() + "$ChannelReadAdvice");
    }

    public static class ChannelReadAdvice {
        @Advice.OnMethodEnter(suppress = Throwable.class)
        public static void onEnter(@Advice.Argument(0) ChannelHandlerContext ctx,
                @Advice.Argument(1) Object message) {
            if (message instanceof HttpRequest) {
                Context context = Context.current();
                ctx.channel().attr(RequestContext.KEY).set(
                        Span.fromContext(context).getSpanContext().isValid() ? context : null);
            }
        }
    }
}
