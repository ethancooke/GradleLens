import groovy.json.JsonOutput
import org.gradle.api.configuration.BuildFeatures
import org.gradle.api.flow.*
import org.gradle.api.services.*
import org.gradle.build.event.BuildEventsListenerRegistry
import org.gradle.tooling.events.FinishEvent
import org.gradle.tooling.events.OperationCompletionListener
import org.gradle.tooling.events.task.*
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.util.UUID
import java.util.concurrent.ConcurrentLinkedQueue
import javax.inject.Inject

abstract class GradleLensCollector : BuildService<GradleLensCollector.Params>, OperationCompletionListener, AutoCloseable, java.util.function.Consumer<BuildWorkResult> {
    interface Params : BuildServiceParameters {
        val home: Property<String>
        val root: Property<String>
        val directory: Property<String>
        val requests: ListProperty<String>
        val exclusions: ListProperty<String>
        val version: Property<String>
        val flags: ListProperty<String>
    }

    // Configuration cache replays parameters. Identity and timestamps must be runtime observations.
    private val id = UUID.randomUUID().toString()
    private val rows = ConcurrentLinkedQueue<Map<String, Any?>>()
    @Volatile private var outcome = "unknown"
    @Volatile private var failure: String? = null
    @Volatile private var scriptFailed = false
    @Volatile private var incomplete = false

    override fun accept(result: BuildWorkResult) {
        val problem = result.failure.orElse(null)
        outcome = if (problem == null) "succeeded" else "failed"
        val causes = generateSequence(problem) { it.cause }.take(10).toList()
        scriptFailed = causes.any { it is GradleScriptException }
        failure = causes.lastOrNull()?.javaClass?.simpleName
    }

    // Free-form messages can contain absolute paths, file contents or credentials.
    private fun reason(text: String): String = when {
        text.contains("No history", true) -> "No previous execution history"
        text.contains("rerun", true) -> "Forced re-execution"
        text.contains("previously", true) && text.contains("failed", true) -> "Previous execution failed"
        text.contains("Output", true) && text.contains("removed", true) -> "Output removed"
        text.contains("Input", true) -> "Input changed"
        text.contains("no outputs", true) -> "No declared outputs"
        text.contains("implementation", true) -> "Implementation changed"
        else -> "Other execution reason"
    }

    private val changedInput = Regex("""^(?:Value of input property|Input property|Input file property) '([A-Za-z_][A-Za-z0-9_.-]{0,79})' (?:has changed|file |has been added|has been removed)""", RegexOption.IGNORE_CASE)
    private val sensitive = Regex("password|passwd|credential|token|secret|signing|private|key|authorization|auth|cookie|bearer", RegexOption.IGNORE_CASE)
    private val propertyRead = Regex("""\b(gradleProperty|hasProperty|findProperty|property)\s*\(\s*["']([A-Za-z_][A-Za-z0-9_.-]{0,79})["']\s*\)""")
    private val ordering = Regex("""\b(mustRunAfter|shouldRunAfter|dependsOn|finalizedBy)\s*\(\s*["'](:?[A-Za-z0-9_:-]{1,120})["']\s*\)""")

    private fun scripts(root: File): List<Map<String, Any>> {
        val base = root.toPath().toRealPath()
        val directories = linkedSetOf("")
        for (task in rows) {
            val parts = task["path"].toString().removePrefix(":").split(':').dropLast(1)
            if (parts.size in 1..8 && parts.all { it.matches(Regex("[A-Za-z0-9_-]{1,80}")) }) {
                directories.add(parts.joinToString("/") + "/")
            }
            if (directories.size == 32) break
        }
        val names = listOf("settings.gradle", "settings.gradle.kts") + directories.flatMap { listOf(it + "build.gradle", it + "build.gradle.kts") }
        var remaining = 1024 * 1024
        val digest = java.security.MessageDigest.getInstance("SHA-256")
        return names.mapNotNull { name ->
            runCatching {
                val path = base.resolve(name)
                if (!Files.isRegularFile(path, java.nio.file.LinkOption.NOFOLLOW_LINKS) || path.toRealPath() != path) return@runCatching null
                val limit = minOf(remaining, 262144)
                if (Files.size(path) > limit) return@runCatching null
                val bytes = Files.newInputStream(path, java.nio.file.LinkOption.NOFOLLOW_LINKS).use { it.readNBytes(limit + 1) }
                if (bytes.size > limit) return@runCatching null
                remaining -= bytes.size
                val markers = mutableListOf<Map<String, Any>>()
                String(bytes, Charsets.UTF_8).lineSequence().forEachIndexed { index, line ->
                    if (markers.size < 128 && line.length <= 4096 && !line.trimStart().startsWith("//")) {
                        for (pattern in listOf(propertyRead, ordering)) {
                            for (match in pattern.findAll(line.substringBefore("//"))) {
                                val (kind, value) = match.destructured
                                if (markers.size < 128 && !sensitive.containsMatchIn(value)) {
                                    markers.add(mapOf("kind" to kind, "name" to value, "line" to index + 1))
                                }
                            }
                        }
                    }
                }
                mapOf("file" to name, "sha256" to java.util.Base64.getEncoder().encodeToString(digest.digest(bytes)), "markers" to markers)
            }.getOrNull()
        }
    }

    override fun onFinish(event: FinishEvent) {
        if (event !is TaskFinishEvent) return
        try {
            val r = event.result
            val status = when (r) {
                is TaskFailureResult -> "failed"
                is TaskSkippedResult -> if (r.skipMessage.contains("NO-SOURCE", true)) "noSource" else "skipped"
                is TaskSuccessResult -> when {
                    r.isFromCache -> "fromCache"
                    r.isUpToDate -> "upToDate"
                    else -> "executed"
                }
                else -> "unknown"
            }
            val execution = r as? TaskExecutionResult
            val reasons = execution?.executionReasons.orEmpty()
            val inputs = reasons.mapNotNull { changedInput.find(it)?.groupValues?.get(1) }
                .filterNot(sensitive::containsMatchIn).distinct().take(16)
            rows.add(mapOf(
                "path" to event.descriptor.taskPath, "result" to status,
                "startMs" to r.startTime, "endMs" to r.endTime,
                "incremental" to execution?.isIncremental,
                "reasons" to reasons.map(::reason).distinct(), "changedInputs" to inputs
            ))
        } catch (_: Exception) { incomplete = true }
    }

    override fun close() {
        try {
            val p = parameters
            val root = File(p.root.get())
            val inbox = File(root, ".gradle/gradlelens/runs")
            val rawSession = System.getenv("GRADLELENS_SESSION")?.takeIf { it.isNotEmpty() }
            val uuidPattern = Regex("^[a-fA-F0-9]{8}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{12}$")
            val client = rawSession?.takeIf { uuidPattern.matches(it) }
            // Never fall back to automatic capture when a launcher session was requested but missing or invalid.
            if (rawSession != null && client == null) return
            val session = client?.let { File(inbox, ".session-$it").toPath() }
                ?.takeIf { Files.isDirectory(it, java.nio.file.LinkOption.NOFOLLOW_LINKS) }
                ?.toFile()
            if (client != null && session == null) return
            // Read at execution time so changing a checkbox also affects cached configurations.
            val home = File(p.home.get())
            if (session == null && File(home, "init.d/gradlelens.init.gradle.kts").exists()) {
                val scope = File(home, "gradlelens/projects-v1.txt")
                if (!scope.isFile) return
                val path = root.canonicalPath
                val included = scope.bufferedReader().use { reader ->
                    reader.readLine() == "# GradleLens included projects v1" && reader.lineSequence().any { it == path }
                }
                if (!included) return
            }
            val destination = session ?: inbox
            val head = runCatching {
                val file = File(root, ".git/HEAD")
                if (file.isFile && file.length() < 512) file.readText().trim() else null
            }.getOrNull()
            val ref = head?.takeIf { it.startsWith("ref: refs/heads/") }?.removePrefix("ref: ")
            val commit = runCatching {
                val file = ref?.takeUnless { it.contains("..") }?.let { File(root, ".git/$it") }
                (if (file != null && file.isFile && file.length() < 128) file.readText().trim() else head)
                    ?.takeIf { it.matches(Regex("[a-f0-9]{40,64}")) }
            }.getOrNull()
            val trace = session?.let { File(it, "explain") }?.takeIf { it.isFile && it.length() <= 16384 }
            val names = trace?.let {
                runCatching {
                    it.readLines().filter { key -> key.matches(Regex("[A-Za-z_][A-Za-z0-9_.-]{0,79}")) && !sensitive.containsMatchIn(key) }
                        .distinct().sorted().takeIf { keys -> keys.size <= 128 }
                }.getOrNull()
            }
            val payload = mapOf(
                "projectProperties" to names,
                "scripts" to if (names != null) runCatching { scripts(root) }.getOrNull() else null,
                "schemaVersion" to 2, "collectorVersion" to "0.2.0", "id" to id, "observedMs" to System.currentTimeMillis(),
                "outcome" to outcome, "failure" to failure, "partial" to incomplete,
                "scriptFailed" to scriptFailed,
                "requests" to p.requests.get(), "exclusions" to p.exclusions.get(),
                "directory" to File(p.directory.get()).relativeToOrNull(root)?.path.orEmpty(),
                "gradle" to p.version.get(), "jdk" to System.getProperty("java.version"),
                "flags" to p.flags.get(),
                "branch" to ref?.removePrefix("refs/heads/"), "commit" to commit,
                "tasks" to rows.toList()
            ) + if (client != null) mapOf("session" to client) else emptyMap()
            val folder = Files.createDirectories(destination.toPath())
            val tmp = Files.createTempFile(folder, ".capture-", ".tmp")
            try {
                Files.writeString(tmp, JsonOutput.toJson(payload))
                val name = if (session == null) "scan-$id.json" else "events.json"
                Files.move(tmp, folder.resolve(name), StandardCopyOption.ATOMIC_MOVE)
            } finally {
                Files.deleteIfExists(tmp)
            }
        } catch (_: Exception) {
            System.err.println("GradleLens could not save this run. Check project directory permissions.")
        }
    }
}

abstract class GradleLensFinish : FlowAction<GradleLensFinish.Params> {
    interface Params : FlowParameters {
        @get:Input val result: Property<BuildWorkResult>
        @get:Input val receiver: Property<java.util.function.Consumer<BuildWorkResult>>
    }
    override fun execute(parameters: Params) {
        parameters.receiver.get().accept(parameters.result.get())
    }
}

abstract class GradleLensPlugin @Inject constructor(
    private val objects: ObjectFactory, private val registry: BuildEventsListenerRegistry, private val flow: FlowScope,
    private val providers: FlowProviders, private val features: BuildFeatures
) : Plugin<Gradle> {
    override fun apply(gradle: Gradle) {
        if (gradle.parent != null) return
        val start = gradle.startParameter
        val root = objects.property(String::class.java).convention(start.currentDir.absolutePath)
        gradle.settingsEvaluated { root.set(rootDir.absolutePath) }
        val options = start.taskNames
        val safeName = Regex("[A-Za-z0-9_:.\\-]+")
        val tasks = options.takeWhile { !it.startsWith("-") && it.matches(safeName) }
        val flags = buildList {
            if (features.configurationCache.active.getOrElse(false)) add("configuration cache")
            if (tasks.size != options.size) add("options omitted")
        }
        val collector = gradle.sharedServices.registerIfAbsent("gradleLensCollector", GradleLensCollector::class.java) {
            parameters.home.set(gradle.gradleUserHomeDir.absolutePath)
            parameters.root.set(root)
            parameters.directory.set(start.currentDir.absolutePath)
            parameters.requests.set(tasks)
            parameters.exclusions.set(start.excludedTaskNames.sorted())
            parameters.version.set(gradle.gradleVersion)
            parameters.flags.set(flags)
        }
        registry.onTaskCompletion(collector)
        flow.always(GradleLensFinish::class.java) {
            parameters.result.set(providers.buildWorkResult)
            parameters.receiver.set(collector)
        }
    }
}
apply<GradleLensPlugin>()
