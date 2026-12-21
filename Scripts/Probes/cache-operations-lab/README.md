# Cache operations probe (Gradle 9)

Offline lab verifying what Gradle's public APIs expose for build-cache operations without using internal APIs or modifying tracked project files.

## Environment tested

- **Gradle:** 9.8.2
- **Launcher / Daemon JVM:** 21.0.10 (JetBrains s.r.o. `21.0.10+-117844308-b1163.108`)
- **Platform:** Apple Silicon macOS
- **Mode:** `--offline --build-cache --no-configuration-cache --warning-mode=fail --console=plain`

## Reproduce

```sh
Scripts/Probes/cache-operations-lab/run-probe.sh
```

The script creates a disposable project and local directory build cache under `.build/lab.cache-ops.*`, uses `JAVA_HOME` (falling back to `/Applications/Android Studio.app/Contents/jbr/Contents/Home`) and `GRADLE_BIN` (falling back to `which gradle`), verifies control runs without the init script produce the same `FROM-CACHE` behavior, runs four scenarios with `cache-ops.init.gradle`, writes `probe-summary.json`, and runs `GRADLELENS_CACHE_OPS_LAB="$lab" swift test --filter CacheOperationsTests`.

## Observed scenarios

Single `@CacheableTask` (`:generateArtifact`) with `@Input Property<String> edition` and local `DirectoryBuildCache`:

| Scenario | Input | Output cleaned | Console | `isFromCache` | `isUpToDate` | Task duration | New cache entries |
| --- | --- | --- | --- | --- | --- | ---: | --- |
| `store` | `edition=alpha` | yes | executed | `false` | `false` | 6 ms | `5239d4572084ee43a9da81fb0befd9a1` (445 bytes) |
| `hit` | `edition=alpha` | yes | `FROM-CACHE` | `true` | `true` | 3 ms | none |
| `key-change` | `edition=beta` | no | executed | `false` | `false` | 3 ms | `65c61d59ec7bc2357da8cfb16740c859` (445 bytes) |
| `reuse-hit` | `edition=alpha` | yes | `FROM-CACHE` | `true` | `true` | 2 ms | none |

Execution reasons observed:
- `store`: `No history is available.`
- `key-change`: `Value of input property 'edition' has changed for task ':generateArtifact'`
- `hit` and `reuse-hit`: empty (restored `FROM-CACHE`)

## Honest API findings: public vs internal

Reflection inspection (read-only metadata check; no internal APIs are invoked to collect data) confirmed:

### What public APIs expose

- `BuildEventsListenerRegistry` exposes **only** `onTaskCompletion(Provider)`.
- `TaskSuccessResult.isFromCache() -> boolean` indicates a cache hit occurred (note: both `isFromCache` and `isUpToDate` are `true` on `FROM-CACHE` restoration).
- `TaskSuccessResult.getExecutionReasons()` explains why an executed task ran (e.g., changed input property name).
- `TaskOperationDescriptor.getOriginPlugin() -> PluginIdentifier` identifies the plugin that registered the task, **not** cache origin.
- `TaskOperationDescriptor.getDependencies()` throws `UnsupportedMethodException` on Gradle 9.8.2 in this listener path.
- `settings.buildCache.local` (`DirectoryBuildCache`) and `settings.buildCache.remote` expose configuration presence/enabled/push flags during `settingsEvaluated` (without reading remote URLs or credentials).

### What public APIs do NOT expose

Without internal Gradle APIs, an init script cannot observe:

- Per-task build-cache key
- Local vs remote cache lookup source for a `FROM-CACHE` hit
- Cache misses vs non-cacheable / skipped-lookup executions
- Cache store outcomes (`stored`, `notStored`, `failed`)
- Cache load/store durations or archive transfer sizes
- Remote cache failure categories (e.g. timeouts, HTTP errors)
- Verifiable producer/origin run identity across builds

### Internal APIs confirmed absent from public surface

The following classes exist only under internal Gradle packages and are not exposed through `BuildEventsListenerRegistry`:

- `org.gradle.internal.operations.BuildOperationListener`
- `org.gradle.caching.internal.operations.BuildCacheLocalLoadBuildOperationType`
- `org.gradle.caching.internal.operations.BuildCacheLocalStoreBuildOperationType`
- `org.gradle.caching.internal.operations.BuildCacheRemoteLoadBuildOperationType`
- `org.gradle.caching.internal.operations.BuildCacheRemoteStoreBuildOperationType`

### Local cache directory observation limitations

In this single-task lab, diffing the local `DirectoryBuildCache` directory before and after each run observes the exact 32-character hex cache entry created (`5239d4572084ee43a9da81fb0befd9a1` for `alpha`, `65c61d59ec7bc2357da8cfb16740c859` for `beta`). However, in real multi-task or concurrent builds, directory diffing cannot correlate cache keys to individual tasks, cannot observe cache hits or misses, and cannot inspect remote cache operations.

## Product implication

- Because Gradle's public APIs do not emit cache keys, store events, remote operations, or lookup durations, GradleLens models cache operations with explicit `EvidenceState` coverage and validates recorded fixtures (`Tests/GradleLensCoreTests/Fixtures/cache-ops-local.json`, `cache-ops-remote.json`).
- **Origin linking rule:** GradleLens only marks a cache hit as `.verified` when local history contains an earlier run in the same project with an exact matching `taskPath`, `cacheKey`, and `.store` + `.stored` operation. Missing keys, mismatched keys, and remote hits with no local producer stay `.unverified`.
