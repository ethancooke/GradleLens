package com.gradlelens.collector;

import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.regex.Pattern;
import javax.inject.Inject;
import org.gradle.StartParameter;
import org.gradle.api.Plugin;
import org.gradle.api.Project;
import org.gradle.api.configuration.BuildFeatures;
import org.gradle.api.flow.FlowProviders;
import org.gradle.api.flow.FlowScope;
import org.gradle.api.invocation.Gradle;
import org.gradle.api.model.ObjectFactory;
import org.gradle.api.provider.Property;
import org.gradle.api.provider.Provider;
import org.gradle.api.provider.ProviderFactory;
import org.gradle.api.services.BuildServiceRegistration;
import org.gradle.api.tasks.testing.Test;
import org.gradle.build.event.BuildEventsListenerRegistry;

public abstract class GradleLensPlugin implements Plugin<Gradle> {
    private static final Pattern SAFE_NAME = Pattern.compile("[A-Za-z0-9_:.\\-]+");

    private final ObjectFactory objects;
    private final BuildEventsListenerRegistry registry;
    private final FlowScope flow;
    private final FlowProviders providers;
    private final BuildFeatures features;
    private final ProviderFactory providerFactory;

    @Inject
    public GradleLensPlugin(
            ObjectFactory objects,
            BuildEventsListenerRegistry registry,
            FlowScope flow,
            FlowProviders providers,
            BuildFeatures features,
            ProviderFactory providerFactory
    ) {
        this.objects = objects;
        this.registry = registry;
        this.flow = flow;
        this.providers = providers;
        this.features = features;
        this.providerFactory = providerFactory;
    }

    @Override
    public void apply(Gradle gradle) {
        if (gradle.getParent() != null) {
            return;
        }
        StartParameter start = gradle.getStartParameter();
        Property<String> root = objects.property(String.class).convention(start.getCurrentDir().getAbsolutePath());
        gradle.settingsEvaluated(settings -> root.set(settings.getRootDir().getAbsolutePath()));
        List<String> options = start.getTaskNames();
        List<String> tasks = new ArrayList<>();
        for (String option : options) {
            if (option.startsWith("-") || !SAFE_NAME.matcher(option).matches()) {
                break;
            }
            tasks.add(option);
        }
        boolean ccActive = Boolean.TRUE.equals(features.getConfigurationCache().getActive().getOrElse(false));
        boolean buildCacheEnabled = start.isBuildCacheEnabled();
        boolean captureDeps = "1".equals(providerFactory.environmentVariable("GRADLELENS_CAPTURE_DEPS").getOrNull());
        List<String> flags = new ArrayList<>();
        if (ccActive) {
            flags.add("configuration cache");
        }
        if (tasks.size() != options.size()) {
            flags.add("options omitted");
        }
        List<String> exclusions = new ArrayList<>(start.getExcludedTaskNames());
        Collections.sort(exclusions);

        Provider<GradleLensCollector> collector = gradle.getSharedServices().registerIfAbsent(
                "gradleLensCollector",
                GradleLensCollector.class,
                spec -> {
                    GradleLensCollector.Params params = spec.getParameters();
                    params.getHome().set(gradle.getGradleUserHomeDir().getAbsolutePath());
                    params.getRoot().set(root);
                    params.getDirectory().set(start.getCurrentDir().getAbsolutePath());
                    params.getRequests().set(tasks);
                    params.getExclusions().set(exclusions);
                    params.getVersion().set(gradle.getGradleVersion());
                    params.getFlags().set(flags);
                    params.getBuildCacheEnabled().set(buildCacheEnabled);
                    params.getConfigurationCacheActive().set(ccActive);
                    params.getDependencyCaptureEnabled().set(captureDeps);
                }
        );
        registry.onTaskCompletion(collector);
        gradle.getLifecycle().beforeProject(GradleLensPlugin::registerTestListeners);
        if (captureDeps) {
            gradle.projectsEvaluated(g -> {
                try {
                    collector.get().markConfigurationComplete();
                } catch (Exception | LinkageError ignored) {
                    // Never affect the build result when telemetry fails.
                }
            });
            gradle.getLifecycle().beforeProject(GradleLensPlugin::registerDependencyObservers);
        }
        flow.always(GradleLensFinish.class, spec -> {
            GradleLensFinish.Params params = spec.getParameters();
            params.getResult().set(providers.getBuildWorkResult());
            params.getReceiver().set(collector.map(c -> c));
        });
    }

    private static void registerTestListeners(Project project) {
        BuildServiceRegistration<?, ?> registration =
                project.getGradle().getSharedServices().getRegistrations().findByName("gradleLensCollector");
        if (registration == null) {
            return;
        }
        @SuppressWarnings("unchecked")
        Provider<GradleLensCollector> service = (Provider<GradleLensCollector>) registration.getService();
        project.getTasks().withType(Test.class).configureEach(task -> {
            try {
                task.usesService(service);
                task.addTestListener(new GradleLensTestListener(task.getPath(), service));
            } catch (Exception | LinkageError ignored) {
                // Task realization can happen long after the bootstrap has returned.
            }
        });
    }

    private static void registerDependencyObservers(Project project) {
        BuildServiceRegistration<?, ?> registration =
                project.getGradle().getSharedServices().getRegistrations().findByName("gradleLensCollector");
        if (registration == null) {
            return;
        }
        @SuppressWarnings("unchecked")
        Provider<GradleLensCollector> service = (Provider<GradleLensCollector>) registration.getService();
        project.getConfigurations().configureEach(configuration -> {
            try {
                configuration.getIncoming().afterResolve(new GradleLensDependencyObserver(service));
            } catch (Exception | LinkageError ignored) {
                // Dependency observation is optional.
            }
        });
    }
}
