package com.gradlelens.collector;

import java.util.function.Consumer;
import org.gradle.api.flow.BuildWorkResult;
import org.gradle.api.flow.FlowAction;
import org.gradle.api.flow.FlowParameters;
import org.gradle.api.provider.Property;
import org.gradle.api.tasks.Input;

public abstract class GradleLensFinish implements FlowAction<GradleLensFinish.Params> {
    public interface Params extends FlowParameters {
        @Input
        Property<BuildWorkResult> getResult();

        @Input
        Property<Consumer<BuildWorkResult>> getReceiver();
    }

    @Override
    public void execute(Params parameters) {
        try {
            parameters.getReceiver().get().accept(parameters.getResult().get());
        } catch (Exception | LinkageError ignored) {
            // A reporting error must preserve the original build result.
        }
    }
}
