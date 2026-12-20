import org.gradle.api.configuration.BuildFeatures
import org.gradle.api.invocation.BuildInvocationDetails
import org.gradle.api.services.BuildService
import org.gradle.api.services.BuildServiceParameters
import org.gradle.build.event.BuildEventsListenerRegistry
import org.gradle.tooling.events.FinishEvent
import org.gradle.tooling.events.OperationCompletionListener
import org.gradle.tooling.events.task.TaskFinishEvent
import org.gradle.tooling.events.task.TaskOperationDescriptor
import org.gradle.tooling.events.task.TaskSuccessResult
import javax.inject.Inject

// Diagnostic only. A timestamp stored in configuration may belong to an earlier invocation.
abstract class EvidenceProbe : BuildService<EvidenceProbe.Params>, OperationCompletionListener {
    interface Params : BuildServiceParameters {
        val configuredStart: Property<Long>
    }

    override fun onFinish(event: FinishEvent) {
        if (event !is TaskFinishEvent) return
        val result = event.result
        val success = result as? TaskSuccessResult
        val deps = try {
            event.descriptor.dependencies.map {
                (it as? TaskOperationDescriptor)?.taskPath ?: "<other>"
            }.sorted().joinToString(",").ifEmpty { "<empty>" }
        } catch (error: Exception) {
            "<${error.javaClass.simpleName}>"
        }
        println("PROBE task=${event.descriptor.taskPath} configuredStart=${parameters.configuredStart.get()}" +
                " start=${result.startTime} end=${result.endTime} dependencies=$deps" +
                " fromCache=${success?.isFromCache} upToDate=${success?.isUpToDate}")
    }
}

abstract class ProbePlugin @Inject constructor(
    private val registry: BuildEventsListenerRegistry,
    private val invocation: BuildInvocationDetails,
    private val features: BuildFeatures
) : Plugin<Gradle> {
    override fun apply(gradle: Gradle) {
        val started = invocation.buildStartedTime
        println("PROBE configuration=$started cacheActive=${features.configurationCache.active.orNull}")
        // Only emit complete intervals in the invocation that observed both callbacks.
        var settingsStart: Long? = null
        var projectsStart: Long? = null
        gradle.beforeSettings { settingsStart = System.nanoTime() }
        gradle.settingsEvaluated {
            settingsStart?.let { println("PROBE settingsNs=${System.nanoTime() - it}") }
        }
        gradle.projectsLoaded { projectsStart = System.nanoTime() }
        gradle.projectsEvaluated {
            projectsStart?.let { println("PROBE projectsNs=${System.nanoTime() - it}") }
        }
        val observer = gradle.sharedServices.registerIfAbsent("lensEvidenceProbe", EvidenceProbe::class.java) {
            parameters.configuredStart.set(started)
        }
        registry.onTaskCompletion(observer)
    }
}

apply<ProbePlugin>()
