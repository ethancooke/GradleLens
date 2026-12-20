import groovy.json.JsonOutput
import org.gradle.api.artifacts.component.ComponentIdentifier
import org.gradle.api.artifacts.component.ModuleComponentIdentifier
import org.gradle.api.artifacts.component.ModuleComponentSelector
import org.gradle.api.artifacts.component.ProjectComponentIdentifier
import org.gradle.api.artifacts.result.ResolvedDependencyResult

object GraphProbe {
    private fun identity(id: ComponentIdentifier): String? = when (id) {
        is ModuleComponentIdentifier -> "${id.group}:${id.module}:${id.version}"
        is ProjectComponentIdentifier -> id.buildTreePath
        else -> null
    }

    fun observe(dependencies: org.gradle.api.artifacts.ResolvableDependencies) {
        val edges = dependencies.resolutionResult.allDependencies.map { edge ->
            val request = edge.requested as? ModuleComponentSelector
            val selected = (edge as? ResolvedDependencyResult)?.selected
            mapOf(
                "from" to identity(edge.from.id),
                "requested" to request?.let { "${it.group}:${it.module}:${it.version}" },
                "selected" to selected?.let { identity(it.id) },
                "conflict" to selected?.selectionReason?.isConflictResolution,
                "unresolved" to (selected == null)
            )
        }
        println("GRAPH " + JsonOutput.toJson(mapOf("configuration" to dependencies.path, "edges" to edges)))
    }
}

gradle.lifecycle.beforeProject {
    configurations.configureEach {
        // Enter only after Gradle resolves the graph. Never request files or artifacts.
        incoming.afterResolve { GraphProbe.observe(this) }
    }
}
