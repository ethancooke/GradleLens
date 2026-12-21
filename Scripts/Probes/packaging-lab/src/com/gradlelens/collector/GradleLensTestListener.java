package com.gradlelens.collector;

import org.gradle.api.provider.Provider;
import org.gradle.api.tasks.testing.TestDescriptor;
import org.gradle.api.tasks.testing.TestListener;
import org.gradle.api.tasks.testing.TestResult;

public final class GradleLensTestListener implements TestListener {
    private final String taskPath;
    private final Provider<GradleLensCollector> collector;

    public GradleLensTestListener(String taskPath, Provider<GradleLensCollector> collector) {
        this.taskPath = taskPath;
        this.collector = collector;
    }

    @Override
    public void beforeSuite(TestDescriptor suite) {
        try {
            collector.get().markTestTaskExecuted();
        } catch (Exception | LinkageError ignored) {
            // Never affect the build result when telemetry fails.
        }
    }

    @Override
    public void afterSuite(TestDescriptor suite, TestResult result) {
    }

    @Override
    public void beforeTest(TestDescriptor testDescriptor) {
    }

    @Override
    public void afterTest(TestDescriptor descriptor, TestResult result) {
        try {
            collector.get().recordTest(taskPath, descriptor, result);
        } catch (Exception | LinkageError ignored) {
            try {
                collector.get().markTestsPartial();
            } catch (Exception | LinkageError ignoredNested) {
                // Never affect the build result when telemetry fails.
            }
        }
    }
}
