# GradleLens capture experiments

> Historical review of `ca651a8`. Source links and reproduction instructions refer to that version. See the [current evaluation](REVIEW_CHECKLIST.md) for the replacement implementation.

These are review notes for [the product and engineering roadmap](REVIEW_AND_ROADMAP.md). The measurements come from a disposable local build, Gradle 9.7.0, OpenJDK 21.0.10 bundled with Android Studio, macOS on Apple Silicon and the collector at `ca651a8`. The app did not run Gradle. I used a cached distribution in offline mode, an isolated Gradle user home and an in-memory Swift history store. No global helper was installed. Absolute timings will vary. File identity, result agreement and measurement boundaries are the assertions that matter.

## Reproduce the collector failures

From this repo with a local JDK and a preinstalled Gradle 9.7.0 on PATH, use a new temporary directory. Use the distribution binary, since a wrapper with a fresh Gradle user home may attempt to download its distribution. Keep the test home separate from the normal one.

```bash
(
  set -eu
  work=$(mktemp -d)
  echo "Test directory is $work"
  export GRADLE_USER_HOME="$work/home"
  cp Sources/GradleLensCore/Resources/gradlelens.init.gradle.kts "$work/capture.init.gradle.kts"
  mkdir -p "$work/sample/sub"
  cd "$work/sample"
  printf "rootProject.name = 'probe'\ninclude 'sub'\n" > settings.gradle
  cat > build.gradle <<'GRADLE'
if (hasProperty('configFail')) throw new GradleException("configuration failed")
tasks.register("probe") { doLast { Thread.sleep(250) } }
tasks.register("breakIt") { doLast { throw new GradleException("task failed") } }
subprojects { tasks.register("child") { doLast { Thread.sleep(50) } } }
GRADLE

  observe_gradle() {
    gradle --offline --console=plain -I "$work/capture.init.gradle.kts" "$@" || echo "Gradle exited $?"
  }
  observe_gradle --configuration-cache probe
  cp -R build/reports/gradlelens "$work/first"
  sleep 2
  observe_gradle --configuration-cache probe
  sleep 2
  observe_gradle --configuration-cache probe
  ls -l "$work/first" build/reports/gradlelens
  for task in breakIt configFail missingTask excluded localized parallel subproject; do
    sleep 1
    case "$task" in
      breakIt) observe_gradle --profile breakIt ;;
      configFail) observe_gradle --profile -PconfigFail probe ;;
      missingTask) observe_gradle --profile missingTask ;;
      excluded) observe_gradle --warning-mode all --profile probe -x child ;;
      localized) observe_gradle -Duser.language=de -Duser.country=DE --profile probe ;;
      parallel) observe_gradle --parallel --max-workers=2 probe child ;;
      subproject) observe_gradle -p sub child ;;
    esac
  done
  cp -R build/reports "$work/before-strict"
  gradle --offline --console=plain --warning-mode fail probe || echo "Control exited $?"
  observe_gradle --warning-mode fail probe
  gradle --offline --stop
)
```

The sleep separates filenames with second resolution. For the pairing test, run the sequence close together. The exact mismatches depend on time, file modification order, locale and which artifacts exist. To isolate the warning test, run the last two builds on a fresh copy of the same project.

| Test | Actual result | Regression test to add |
|---|---|---|
| Three configuration-cache invocations | One scan path. On the last reuse Gradle said 631 ms. JSON reported 15,344 ms with the task starting at 15,085 ms. | Three distinct immutable identities. Adding idle time between builds must never increase a measured interval inside the next build. |
| Task throws | Gradle failed in 355 ms. HTML total 355 ms, blank task result. JSON failed, 23 ms. | Preserve the failure signal and the two measurement scopes. Never present the shorter interval as the total. |
| Project configuration throws | Exit 1, no new scan or profile observed. | Record failure when the hook is registered early enough. Otherwise report a coverage limitation. |
| Unknown task | Exit 1. Only HTML, parsed as succeeded. | No success without positive evidence. |
| Excluded task | HTML said `-x child probe`. JSON split `probe` and excluded `child`. | Same invocation semantics across inputs, distinct from plain `probe`. |
| German JVM locale | Successful Gradle build. JSON contained `"durationSeconds": 0,695` and failed Swift decoding. | Use integer milliseconds or locale-independent serialization. Surface rejected artifacts. |
| Two parallel tasks | Both started at +15 ms. Durations 256 and 56 ms. JSON reported 312 ms task execution, 276 ms total. Gradle reported 615 ms. | Sum 312 ms, union 256 ms, span 256 ms. Preserve Gradle elapsed separately. |
| Subproject | `-p sub child` wrote under `sub/build` and called the subdirectory the root. | Record the settings root and invocation directory separately. |
| Strict warnings | Control passed. With helper, deprecated API at line 239, exit 1, JSON succeeded. | Compare Gradle exit and warnings with and without helper. A successful task is insufficient evidence of successful invocation. |

## Replay through the actual Swift core

I linked a small temporary executable to the debug core and called `ProjectDiscoveryService.project`, `BuildHistoryStore.inMemory`, `upsertProject`, `BuildIndexer.index`, `builds(forProjectID:)` and `loadDetail`. For each row I separately parsed its attached profile with `ProfileReportParser`. Before the strict-warning control, the ten instrumented invocations above left five valid scans, one invalid scan and four HTML files. The importer returned **five builds, one failure**. Running the indexer again returned five skipped and one failure.

| Scan command | Assigned profile command | Same invocation? |
|---|---|---|
| `child` from `sub` | `probe` | No |
| `probe child` | `-x child probe` | No |
| `probe` excluding `child` | `missingTask` | No |
| `breakIt` | `breakIt` | Yes |
| Cache-reused `probe` | None | No profile requested |

The newest scans without profiles consumed the closest available profiles. This hid a failed invocation under a successful one. This short adversarial sequence demonstrates a failure mode. It cannot estimate the frequency in day-to-day use. A deterministic unit test needs only a scan for task A and an HTML profile for task B two seconds apart. Expect two separate observations. Then add an ambiguous same-command case and permute arrival order.

I also replayed the existing external GradleTestData fixture. It indexed 14 builds with zero reported errors, including a `help` scan of 4,731.044 s with a 2 ms task at offset 4,731.030 s. That pattern is consistent with the reproduction. The original invocation cannot be reconstructed from that file alone. Separately, I compared the fixture’s 30-task `assemble` run against itself with the baseline detail removed to simulate cleanup. All 30 tasks appeared as additions.

## A small working lifecycle probe

This standalone experiment uses a new service instance ID, the [task event registry](https://docs.gradle.org/current/javadoc/org/gradle/build/event/BuildEventsListenerRegistry.html) and the incubating [build work result provider](https://docs.gradle.org/current/javadoc/org/gradle/api/flow/FlowProviders.html). It prints diagnostics only. Save as a separate temporary `lifecycle.init.gradle.kts` and substitute it for the capture script in the test project. Keep it out of global init.d.

```kotlin
import org.gradle.api.flow.*
import org.gradle.api.services.*
import org.gradle.api.configuration.BuildFeatures
import org.gradle.build.event.BuildEventsListenerRegistry
import org.gradle.tooling.events.*
import org.gradle.tooling.events.task.TaskFinishEvent
import javax.inject.Inject
import java.util.UUID
import java.util.concurrent.atomic.AtomicInteger

abstract class EventSink : BuildService<BuildServiceParameters.None>, OperationCompletionListener, AutoCloseable {
    val id = UUID.randomUUID()
    val count = AtomicInteger()
    override fun onFinish(event: FinishEvent) {
        if(event is TaskFinishEvent) count.incrementAndGet()
    }
    fun emit(kind: String) {
        println("REVIEW $kind $id n=$count")
    }
    override fun close() { emit("closed") }
}
abstract class Summary : FlowAction<Summary.P> {
    interface P : FlowParameters {
        @get:Input val result: Property<BuildWorkResult>
        @get:ServiceReference("sink") val sink: Property<EventSink>
    }
    override fun execute(p: P) {
        p.sink.get().emit(if(p.result.get().failure.isPresent) "failed" else "ok")
    }
}
abstract class CollectorPlugin @Inject constructor(val reg:BuildEventsListenerRegistry, val flows:FlowScope, val providers:FlowProviders, val features:BuildFeatures): Plugin<Gradle> {
    override fun apply(gradle: Gradle) {
        val svc = gradle.sharedServices.registerIfAbsent("sink",EventSink::class.java) {}
        reg.onTaskCompletion(svc)
        println("REVIEW active=${features.configurationCache.active.orNull}")
        flows.always(Summary::class.java) {
            parameters.result.set(providers.buildWorkResult)
            parameters.sink.set(svc)
        }
    }
}
apply<CollectorPlugin>()
```

On 9.7.0, two `--configuration-cache --warning-mode fail probe` runs stored then reused the configuration, both succeeded and printed different UUIDs. Each had one task. The throwing task yielded a failed work result with one task. The configuration error and the missing task each yielded a failed work result with zero tasks.

The experiment does **not** prove final client exit status, complete event delivery before the flow action, support for all Gradle versions, or whole-build timing. In particular, direct injection of [BuildInvocationDetails](https://docs.gradle.org/current/javadoc/org/gradle/api/invocation/BuildInvocationDetails.html) failed in both the build service and the flow action on this Gradle version. The API describes task/plugin injection. Reading its value at plugin application and caching that value would still have the stale-state problem. Use event timestamps for the observed interval until an independent elapsed-time source passes the reuse test. Exercise delayed events, cancellation, composite builds, concurrent invocations and helper write failures before shipping.
