package com.gradlelens.collector;

import java.util.ArrayList;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Set;
import org.gradle.api.Action;
import org.gradle.api.artifacts.ResolvableDependencies;
import org.gradle.api.artifacts.component.ComponentIdentifier;
import org.gradle.api.artifacts.component.ComponentSelector;
import org.gradle.api.artifacts.component.ModuleComponentIdentifier;
import org.gradle.api.artifacts.component.ModuleComponentSelector;
import org.gradle.api.artifacts.component.ProjectComponentIdentifier;
import org.gradle.api.artifacts.component.ProjectComponentSelector;
import org.gradle.api.artifacts.result.ComponentSelectionReason;
import org.gradle.api.artifacts.result.DependencyResult;
import org.gradle.api.provider.Provider;

public final class GradleLensDependencyObserver implements Action<ResolvableDependencies> {
    private final Provider<GradleLensCollector> collector;

    public GradleLensDependencyObserver(Provider<GradleLensCollector> collector) {
        this.collector = collector;
    }

    @Override
    public void execute(ResolvableDependencies dependencies) {
        if (dependencies == null) {
            return;
        }
        try {
            String path = dependencies.getPath();
            // Only inspect the already-resolved graph; never request files, artifacts, or other configurations.
            Set<? extends DependencyResult> allDependencies = dependencies.getResolutionResult().getAllDependencies();
            collector.get().recordDependencyGraph(path, allDependencies);
        } catch (Exception | LinkageError ignored) {
            try {
                collector.get().markDependenciesPartial();
            } catch (Exception | LinkageError ignoredNested) {
                // Never affect the build result when telemetry fails.
            }
        }
    }

    static String componentId(ComponentIdentifier id) {
        if (id instanceof ModuleComponentIdentifier module) {
            return module.getGroup() + ":" + module.getModule() + ":" + module.getVersion();
        }
        if (id instanceof ProjectComponentIdentifier project) {
            return project.getBuildTreePath();
        }
        return null;
    }

    static String selectorId(ComponentSelector selector) {
        if (selector instanceof ModuleComponentSelector module) {
            return module.getGroup() + ":" + module.getModule() + ":" + module.getVersion();
        }
        if (selector instanceof ProjectComponentSelector project) {
            return project.getProjectPath();
        }
        return null;
    }

    static List<String> allowlistedReasons(ComponentSelectionReason reason) {
        if (reason == null) {
            return List.of();
        }
        Set<String> reasons = new LinkedHashSet<>();
        if (reason.isConflictResolution()) {
            reasons.add("Conflict resolution");
        }
        if (reason.isForced()) {
            reasons.add("Forced");
        }
        if (reason.isSelectedByRule()) {
            reasons.add("Selected by rule");
        }
        if (reason.isConstrained()) {
            reasons.add("Constraint");
        }
        if (reason.isExpected()) {
            reasons.add("Requested");
        }
        return new ArrayList<>(reasons);
    }
}
