# Automatic capture baseline

**Keep setup outside the project. Investigate first-run cost before expanding the helper.** Installing the [current init script](../Sources/GradleLensCore/Resources/gradlelens.init.gradle.kts) added roughly four seconds on the first invocation in these empty Gradle homes, even for an excluded project. Warm differences were much smaller. This experiment measures the whole invocation. It cannot say how much of the difference came from script compilation, daemon startup or event handling.

## Reproduce locally

Use an installed Gradle distribution, JDK 21 and Python 3.9+ with its standard library. Set `GRADLE_BIN` to the distribution executable to test a particular version. Run from the repository root on an otherwise idle machine.

```sh
Scripts/test-capture.sh --benchmark
Scripts/test-capture.sh --probe
```

The [benchmark](../Scripts/benchmark-capture.py) copies [BuildLab](../Examples/BuildLab/build.gradle) into three fresh directories, each with its own Gradle home and daemon. **Off** has no helper. **Included** has the helper installed with the project checked. **Excluded** has the same helper and an empty project list. Neither command changes the user's Gradle home or installs anything in a real project. Builds run offline with strict warnings.

The printed lab directory retains logs, copied projects, Gradle homes and reports. `benchmark.json` includes toolchain output, helper checksum, commands, exits, observed task results, configuration-cache messages, elapsed milliseconds and report sizes. Review local paths before sharing. A missing summary means the run did not finish validation.

For each mode, run `verifyShop` once from scratch, repeat nine times without the configuration cache, store a configuration, reuse it nine times and deliberately fail verification once. The build cache stays enabled. Each round rotates which mode runs first. The benchmark times the Gradle process with a monotonic clock, including startup and shutdown. The timer excludes fixture setup, report parsing and validation.

Adjust the two repeated phases with `--benchmark --repetitions 15`. Run the whole command again to sample another fresh home. CI uses one repetition to check behavior only. The separate [integration suite](REVIEW_CHECKLIST.md) exercises launcher capture, SQLite replay and the UI.

## Results

Baseline helper at `d68b9c5`, Apple Silicon, macOS 26.6.2, JetBrains JDK 21.0.10. Each row shows sample count **per mode**, median elapsed milliseconds and the median difference between each instrumented run and its same-round control. The median of paired differences can differ from the difference between column medians.

| Gradle | Scenario | n | Off | Included | Δ included | Excluded | Δ excluded |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 9.7.0 | Fresh home | 1 | 3792.2 | 7842.2 | +4050.0 | 7912.7 | +4120.5 |
| 9.7.0 | Warm | 9 | 461.0 | 457.8 | +6.0 | 441.4 | −14.0 |
| 9.7.0 | Store | 1 | 861.5 | 936.1 | +74.6 | 852.5 | −9.0 |
| 9.7.0 | Reuse | 9 | 466.3 | 476.1 | −0.6 | 475.0 | +8.9 |
| 9.7.0 | Failure | 1 | 570.5 | 573.9 | +3.4 | 560.1 | −10.4 |
| 9.7.1 | Fresh home | 1 | 3499.1 | 7604.5 | +4105.4 | 7501.2 | +4002.1 |
| 9.7.1 | Warm | 9 | 380.3 | 391.8 | +9.3 | 379.1 | −1.2 |
| 9.7.1 | Store | 1 | 696.4 | 675.8 | −20.6 | 671.7 | −24.7 |
| 9.7.1 | Reuse | 9 | 385.6 | 379.8 | −2.7 | 374.9 | −10.7 |
| 9.7.1 | Failure | 1 | 460.9 | 493.0 | +32.1 | 449.5 | −11.3 |
| 9.8.2 | Fresh home | 1 | 3864.4 | 8516.1 | +4651.7 | 8166.4 | +4302.0 |
| 9.8.2 | Warm | 9 | 432.3 | 435.8 | +3.7 | 451.8 | +9.8 |
| 9.8.2 | Store | 1 | 864.1 | 959.4 | +95.3 | 824.2 | −39.9 |
| 9.8.2 | Reuse | 9 | 439.7 | 438.5 | −1.8 | 430.8 | −1.5 |
| 9.8.2 | Failure | 1 | 445.6 | 463.4 | +17.8 | 455.7 | +10.1 |

All 189 invocations matched expected exits and task outcomes, including nine deliberate failures. All 63 included runs wrote one matching report each (799–861 bytes). No reports appeared in the off or excluded groups. All expected configuration-cache reuses succeeded.

These are small local builds. Negative deltas are consistent with noise. Each fresh-home series starts with the control, so host warm-up can bias that comparison. Repeat with multiple fresh homes and a large Android project before extrapolating to daily IDE usage.

## Proposed budget

- **Correctness is mandatory.** Reject changed exit codes, task results, fixture outputs, lost configuration-cache reuse, unexpected reports or missing events.
- **Warm and reused runs.** Investigate a median paired increase above 25 ms in either mode across two independent nine-pair runs. This allows some margin over the roughly 15 ms variation seen here. Treat it as a local investigation threshold.
- **Fresh homes.** Target less than one second of extra client time in both modes. The current helper misses that target. Compare at least three fresh homes per mode with a minimal bootstrap and a locally compiled collector before deciding on packaging. Also test installing into an already warm Gradle home.

## Public API probe

`--probe` loads a [lab-only init script](../Scripts/Probes/evidence.init.gradle.kts) in a separate Gradle home. It runs 11 scenarios in a disposable copy of BuildLab, then checks the logs with the [Swift inspector and integration tests](../Tests/GradleLensCoreTests/ConfigurationCacheTests.swift). The first four scenarios run the fixture, repeat unchanged, clean outputs and restore them. Logs are one directory above the printed BuildLab path.

| Question | Result on Gradle 9.7.0, 9.7.1 and 9.8.2 | Product decision |
| --- | --- | --- |
| Can a plugin read [build start time](https://docs.gradle.org/current/javadoc/org/gradle/api/invocation/BuildInvocationDetails.html) during configuration and pass it to a service? | Yes, but on reuse the service received the original invocation's timestamp. Task timestamps advanced. | Keep automatic task span separate from launcher elapsed time. Never use the configured timestamp for a reused invocation. |
| Does the [task descriptor](https://docs.gradle.org/current/javadoc/org/gradle/tooling/events/task/TaskOperationDescriptor.html) expose dependencies here? | The task completion listener received `UnsupportedMethodException` even for `:verifyShop`, which has two known prerequisites. | Treat edges as unknown. An overlap chart alone cannot establish a critical path. |
| Can the [task result](https://docs.gradle.org/current/javadoc/org/gradle/tooling/events/task/TaskSuccessResult.html) distinguish restoration from unchanged work? | Both flags were false on first execution. Only `isUpToDate` was true on repeat. Both flags were true after restoring outputs from cache. | Check `isFromCache` first. An executed task alone does not establish a cache miss or reveal a key. |

These observations apply to the specific listener and configuration path tested. See [milestone 1](../roadmap.md#1-capture-engine) for the remaining probes.

## Configuration timing and invalidation

On Gradle 9.7.0, 9.7.1 and 9.8.2 with JDK 21, all 33 scenarios passed. The probe measures elapsed time between two pairs of callbacks using a monotonic clock. Settings covers `beforeSettings` through `settingsEvaluated`. Project evaluation covers `projectsLoaded` through `projectsEvaluated`. Neither interval includes everything Gradle does before task execution.

| Log | Completed intervals | What the inspector saw |
| --- | --- | --- |
| `first`, `clean` | Both | Stored. No prior entry for that task selection. |
| `reuse`, `restored` | Neither | Reused. The second case also restored task outputs from the build cache. |
| `input` | Neither | Reused. Changing `edition` reran both render tasks. |
| `property` | Both | Stored. The configuration reads `serialized`, so changing it prevented reuse. |
| `edited` | Both | Stored. Editing the copied build script prevented reuse. |
| `property-reuse`, `edited-reuse` | Neither | Reused. The earlier reason and timings did not carry over. |
| `failed` | Settings only | Stored, even though project evaluation failed. |
| `disabled` | Both | Unconfirmed. The probe knew the cache was inactive, but the ordinary console had no final cache message. |

The script edit adds a 250 ms delay during project evaluation. The measured project intervals were 328 ms, 309 ms and 311 ms respectively. On the next invocation [Gradle skipped configuration callbacks](https://docs.gradle.org/current/userguide/configuration_cache.html). Missing intervals remain unknown. There is no zero-duration sample or previously observed duration to include in trends.

**What ships in the app** — [Inspect a console log](GETTING_STARTED.md#check-configuration-cache-reuse) for the reported outcome and a filtered reason. Those messages are separate from the callback measurements. The probe markers stay in the lab. The installed helper and stored history format are unchanged.

## Test executions and retries

Run `Scripts/test-capture.sh --tests` with JDK 21 and an installed Gradle distribution. The [fixture runner](../Scripts/Probes/test-lab.sh) looks for `junit-4.13.2.jar` and `hamcrest-core-1.3.jar` in the local Gradle dependency cache or a directory specified by `GRADLELENS_TEST_LIBS`. Use an absolute path. CI provisions these two jars separately from Maven Central. The runner verifies both checksums before use. All Gradle commands run offline in a new home with a disposable [TestLab](../Examples/TestLab) project. The libraries are only used for this fixture.

The [lab init script](../Scripts/Probes/tests.init.gradle.kts) registers a [TestListener](https://docs.gradle.org/current/javadoc/org/gradle/api/tasks/testing/TestListener.html) on JVM test tasks. It emits a row for each completed test with the task, suite, class, case name, result, start and end timestamps and failure count. The fixture's [JUnit runner](../Examples/TestLab/src/test/java/lab/RetryTest.java) retries a failed method once, exposing both attempts to Gradle. The [Gradle XML merge option](https://docs.gradle.org/current/userguide/java_testing.html) controls how those attempts appear in the file. No third-party retry plugin was tested.

Across Gradle 9.7.0, 9.7.1 and 9.8.2, the [Swift checks](../Tests/GradleLensCoreTests/TestExecutionTests.swift) validated 11 invocations and 19 observed test events per version. Five invocations per version deliberately exited with failures. The three uninstrumented controls matched the corresponding XML outcomes, names and retry counts.

| Scenario | Live test events per run | XML evidence |
| --- | ---: | --- |
| First run and forced execution with configuration reuse | 2 | One pass and one skip, with row timings |
| Up-to-date task and restoration from the build cache after clean | 0 | XML still exists or is restored. The tests did not execute again. |
| Separate attempts | 5 | Five rows, including three failures. Duplicate names alone cannot establish retry intent. |
| Merged attempts and a second execution with configuration reuse | 5 | Three rows. One failure after a retry, one pass on retry and one ordinary pass. |

**Decision for automatic capture** — Preserve individual executions and their task scope. Never count an existing XML file as proof of a fresh test execution. For the [manual inspector](GETTING_STARTED.md#inspect-test-results), count actual test case rows and label only explicit retries. Assertion bodies, stack traces and standard streams stay out of the summary. The installed helper still collects task events only.

## Dependency resolution

Run `Scripts/test-capture.sh --dependencies` with JDK 21 and an installed Gradle distribution. The [runner](../Scripts/Probes/dependency-lab.sh) generates a local Maven repository and runs ten scenarios in two fresh copies of [DependencyLab](../Examples/DependencyLab/build.gradle) with separate Gradle homes. The control has no init script. The [observer](../Scripts/Probes/dependencies.init.gradle.kts) reads Gradle's [resolution result](https://docs.gradle.org/current/javadoc/org/gradle/api/artifacts/ResolvableDependencies.html) only inside `incoming.afterResolve`. It never requests artifact files. Gradle runs offline with no remote repositories configured.

All 30 pairs matched on Gradle 9.7.0, 9.7.1 and 9.8.2. Six of the 60 builds deliberately failed on a missing module. The fixture records resolution starts independently and fails if either module resolves `unusedRuntime`. [Swift tests](../Tests/GradleLensCoreTests/DependencyProbeTests.swift) compare those records, task results, configuration-cache outcomes and expected edges. The runner checks selected JARs byte for byte against the local repository.

| Scenario | Observation |
| --- | --- |
| `idle` | No configurations resolved. |
| `empty` | One configuration resolved with zero edges. |
| `metadata` | Gradle read a descriptor without a JAR. The observer captured one edge and the build succeeded. |
| `single` | Only catalog resolved its runtime dependencies. |
| `both`, `uncached` | Both modules requested `store:1.0`, which requests `shared:1.0`. Checkout also requested `shared:2.0` directly. Gradle selected 2.0 in checkout and 1.0 in catalog. |
| `reuse`, `forced` | Configuration reuse produced no fresh graph callbacks, even with `--rerun-tasks`. |
| `changed` | Upgrading catalog to `store:2.0` changed its transitive request to `shared:2.0`. Checkout stayed unchanged. |
| `missing` | The requested module had no selected component. Both builds failed for the same reason. |

Compare the `GRAPH` lines in `observed/both.log` and `observed/changed.log` in the printed lab directory. The fixture uses synthetic module identifiers. Its results cover regular module requests and version conflicts in these configurations. Other configuration types, variants and included builds still need testing.

**Decision for automatic capture** — Record coverage per configuration. An absent callback cannot establish that dependencies disappeared. Never force resolution to fill that gap. The installed helper still omits graphs. The app can [identify resolution failures](GETTING_STARTED.md#inspect-a-dependency-failure) in a selected Gradle log.

## Collector packaging comparison

To investigate the ~4 s fresh-home cost above, [the packaging lab](../Scripts/Probes/packaging-lab/benchmark-packaging.py) compared the legacy Kotlin DSL init script (`kts`) against a 360-byte Groovy bootstrap loading a locally compiled 16 KB Java 21 collector JAR (`jar`) and a 347-byte Kotlin DSL bootstrap loading the same JAR (`ktsb`).

Run on Apple Silicon, macOS 26.6.2, Gradle 9.8.2, JetBrains JDK 21.0.10 across **three independent fresh Gradle homes** per mode (`n = 3` for `first`, `store`, `failure`; `n = 15` for `warm` and `reuse`; 273 builds plus trace, git, `changedInputs` and toggle-off configuration-cache parity checks). Reproducible via `python3 Scripts/Probes/packaging-lab/benchmark-packaging.py --fresh-homes 3 --repetitions 5 --include-kts-bootstrap`.

| Case | n | Off | `kts` Δ inc | `kts` Δ exc | `jar` Δ inc | `jar` Δ exc | `jar` vs `kts` (inc / exc) | `ktsb` Δ inc | `ktsb` Δ exc |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Fresh home | 3 | 3510.8 | +4155.3 | +3967.1 | +252.2 | +242.0 | −3876.6 / −3725.0 | +3499.2 | +3541.4 |
| Warm | 15 | 781.5 | +17.6 | −5.5 | +16.0 | +4.1 | −4.6 / −2.5 | +25.5 | +12.0 |
| Store | 3 | 1175.9 | −9.5 | −5.1 | −18.3 | +27.4 | −19.0 / +43.6 | +56.9 | +91.6 |
| Reuse | 15 | 785.9 | +12.1 | +5.0 | −7.5 | −1.5 | −27.0 / −5.6 | −7.3 | +4.2 |
| Failure | 3 | 862.3 | −30.4 | −17.3 | −43.5 | −20.6 | −9.1 / −17.0 | −41.8 | −22.4 |

Even a 347-byte Kotlin DSL bootstrap still added +3.5 s on fresh homes, showing that Kotlin DSL init-script compilation dominates the overhead. The Groovy bootstrap + local Java 21 JAR cut fresh-home cost by ~3.8 s into the `< 1 s` budget (+252 ms included, +242 ms excluded), stayed within the `< 25 ms` warm/reuse budget and preserved byte-for-byte schema v2 parity.

**Decision** — Ship the minimal Groovy bootstrap (`init.d/gradlelens.init.gradle`) and offline local collector JAR (`gradlelens/gradlelens-collector.jar`), migrating recognized older `gradlelens.init.gradle.kts` installations cleanly through Settings.

## Cache eligibility and operations probes

Run `Scripts/Probes/cache-eligibility-lab/run-probe.sh` and `Scripts/Probes/cache-operations-lab/run-probe.sh` offline on Gradle 9.8.2 + JDK 21:

- **Cache eligibility (`cache-eligibility-lab`):** `BuildFeatures.buildCache` does not exist on Gradle 9.8.2 (`BuildFeatures` exposes only `configurationCache` and `isolatedProjects`), and `StartParameter.isBuildCacheEnabled()` is replayed from cached parameters on configuration-cache reuse. `TaskSuccessResult.isFromCache()` reliably proves `.cacheable`, `TaskExecutionResult.getExecutionReasons()` reliably exposes `"Task has not declared any outputs..."` (`.ineligible`), and `--no-build-cache` is reported as `.disabled` only when the configuration cache is inactive. Other eligibility cases stay honestly `.unknown` (`"Unconfirmed with configuration cache"` or `"Cache eligibility not exposed by task event"`). `UP-TO-DATE` never counts as a cache hit and `executed` never proves a cache miss.
- **Cache operations (`cache-operations-lab`):** Public `BuildEventsListenerRegistry` exposes only `onTaskCompletion` (`isFromCache`, `isUpToDate`, `executionReasons`). Per-task cache keys, local vs remote source of a hit, misses, store outcomes, durations, archive sizes and remote failure categories exist only in Gradle internal operations (`org.gradle.internal.operations.BuildOperationListener` / `org.gradle.caching.internal.operations.*`). GradleLens stays on public APIs, models cache operations and verifiable origin linking in [CacheOperations.swift](../Sources/GradleLensCore/Models/CacheOperations.swift), and validates local/remote scenarios via recorded fixtures. See [cache-operations-lab/README.md](../Scripts/Probes/cache-operations-lab/README.md).

## Performance probes (Milestone 3)

Verified offline on Apple Silicon, macOS 26.6.2, Gradle 9.8.2 and JetBrains JDK 21.0.10:

- **Pre-task delay isolation (`Scripts/Probes/elapsed-accounting-lab/run-probe.sh`):** Injecting a 600 ms configuration delay (`-PconfigDelayMs=600`) increased `projectsLoaded → projectsEvaluated` by +620.7 ms and `beforeFirstTask` by +723 ms while leaving `taskSpan` (+2 ms) and `cumulativeTaskWork` (+2 ms) effectively unchanged. Wall-clock intervals reconcile to `clientElapsed` while keeping `cumulativeTaskWork` separate and labeling unexplained intervals.
- **Configuration-cache reuse & invalidation (`Scripts/Probes/config-cache-lab/run-probe.sh`):** Across 5 runs (`first-store`, `second-reuse`, `task-input-still-reuses`, `config-property-invalidates`, `disabled-no-cc`), changing a task input preserved `.reused` with no invalidation reason, while changing a tracked Gradle property produced `.invalidated` + `.gradlePropertyChanged` with zero leaked paths or seeded secrets.
- **Configuration cost attribution (`Scripts/Probes/config-attribution-lab/run-probe.sh`):** On Gradle 9.8.2 with a slow `buildSrc` convention plugin (~355 ms `apply` + ~155 ms `afterEvaluate`) applied only to `:slow-app`, `gradle.afterProject` fired before `project.afterEvaluate`. Public APIs measure settings, project evaluation envelope, per-project script/apply windows and an `afterEvaluate` upper bound, while `Plugin.apply` boundaries remain unavailable without internal APIs (`whenPluginAdded` fires after `apply`). Nested child costs are subtracted from `selfDuration` and never inflate `summedProjectDuration`; configuration-cache reuse skips all callbacks and stays `.missing`. See [config-attribution-lab/README.md](../Scripts/Probes/config-attribution-lab/README.md).
- **Local resource sampling (`ResourceSampler`):** Sampling CPU, RSS and process disk I/O via `proc_pid_rusage`, plus machine-wide CPU, memory pressure, thermal state and aggregate interface byte counters via `host_statistics64`, `sysctlbyname`, `ProcessInfo.thermalState` and `getifaddrs`, measured **0.18 ms/sample** overhead during a live 16 MB + CPU burst workload.

## Dependency probes (Milestone 5)

Verified offline on Gradle 9.8.2 + JetBrains JDK 21.0.10:

- **Optional resolved graph capture (`Scripts/Probes/dependency-capture-lab/run-probe.sh`):** Enabled via `GRADLELENS_CAPTURE_DEPS=1` using passive `incoming.afterResolve`. Across 6 DependencyLab scenarios (`disabled`, `empty`, `both`, `reuse`, `changed`, `missing`), `unusedRuntime` was never resolved, `empty` produced an observed empty graph (`.empty`), `reuse` (configuration cache reused) skipped callbacks and produced `.missing`, `both`/`changed` captured conflicts and allowlisted selection reasons, and `missing` preserved exit 1 with `unresolved: true`.
- **Resolution phase profiling (`Scripts/Probes/resolution-profile-lab/run-probe.sh`):** Measured `:eager-config:eagerRuntime` as `.configuration` (`91.34 ms` nested inside `426.74 ms` configuration) and `:lazy-exec:lazyRuntime` as `.execution` (`5.74 ms` nested inside `28.54 ms` task execution) without touching `:unused:unusedRuntime` or double-counting resolution inside wall-clock totals.
- **Repository delays (`Scripts/Probes/repository-delay-lab/README.md`):** Confirmed per-HTTP request counts, durations, transfer sizes and HTTP failure status codes exist only in Gradle internal resource build operations (`org.gradle.internal.resource.ExternalResourceRead*BuildOperationType` / `BuildOperationListener`). Real public-API captures report `.missing`; network delay analysis and host/credential/query sanitization are verified with offline replay fixtures.
