# Repository delays probe (Gradle 9)

Offline lab verifying what Gradle 9 public APIs expose for repository definitions, requests, durations, failures, and transfer sizes without using internal APIs, network access, or project edits.

## Environment tested

- **Gradle:** 9.8.2
- **Launcher / Daemon JVM:** 21.0.10 (JetBrains s.r.o. `21.0.10+-117844308-b1163.108`)
- **Platform:** Apple Silicon macOS
- **Mode:** `--offline --no-configuration-cache --warning-mode=fail --console=plain`

## Reproduce

```sh
Scripts/Probes/repository-delay-lab/run-probe.sh
```

The script creates a disposable project and synthetic local Maven repository (`com.lab:sample-lib:1.0`) under `.build/lab.repo-delay.*`, uses `JAVA_HOME` (falling back to `/Applications/Android Studio.app/Contents/jbr/Contents/Home`) and `GRADLE_BIN` (falling back to `which gradle`), runs an uninstrumented control build, runs `repo-probe.init.gradle` against an identical copy with a mock credentialed corporate repository entry (`corpMock`, excluded from `com.lab` resolution and never contacted), confirms zero leaked secrets in the probe log and `probe-summary.json`, verifies identical resolution output, and runs `GRADLELENS_REPO_DELAY_LAB="$lab" swift test --filter RepositoryDelaysTests`.

## Observed offline scenario

| Repository | Scope | Scheme | Host label emitted | `isPrivate` | `redactedCredentials` | `redactedQuery` |
| --- | --- | --- | --- | --- | --- | --- |
| `localLab` | `settings` | `file` | `local-file` | `true` | `false` | `false` |
| `corpMock` | `settings` | `https` | `private-repository` | `true` | `true` | `true` |

Resolution observed on `:sampleClasspath` via `incoming.afterResolve`:
- `components = 2`, `dependencies = 1`, `unresolved = 0`
- Control output matched observed output byte-for-byte.
- Seeded mock tokens (`probeuser`, `PROBE_SECRET_PASS`, `artifactory.corp.internal`, `PROBE_QUERY_999`, `apiKey`) were absent from both `observed.log` and `probe-summary.json`.

## Honest API findings: public vs internal

Reflection inspection was strictly read-only (`Class.forName` existence/package check; no internal listener or operation API was instantiated or registered).

### What public APIs expose

- `BuildEventsListenerRegistry` exposes **only** `onTaskCompletion(Provider)`.
- `ArtifactRepository` and `MavenArtifactRepository` expose configuration-time repository definitions (`getName()`, `getUrl()`, `getArtifactUrls()`, `credentials(...)`, `authentication(...)`).
  - GradleLens **must not** call `getCredentials()` or emit raw URLs/paths/query strings; only URL scheme, allowlisted public host classification, and boolean redaction flags are safe to inspect.
- `ResolvableDependencies.incoming.afterResolve` and `ResolutionResult` expose resolved components, dependency edges, requested attributes, and `UnresolvedDependencyResult` counts.

### What public APIs do NOT expose

Without internal Gradle APIs, an init script cannot observe:

- Per-HTTP repository request counts (metadata vs artifact vs HEAD)
- Per-request network durations or retry timings
- Network transfer sizes (local JAR size on disk is not wire transfer size)
- HTTP status codes or failure categories (`timeout`, `unauthorized`, `connectionFailed`, `serverError`, `notFound`)
- Which repository served a cached or previously downloaded artifact

### Internal APIs confirmed on Gradle 9.8.2

| Class | Exists | Package | Internal |
| --- | --- | --- | --- |
| `org.gradle.internal.operations.BuildOperationListener` | `true` | `org.gradle.internal.operations` | `true` |
| `org.gradle.internal.resource.ExternalResourceReadBuildOperationType` | `true` | `org.gradle.internal.resource` | `true` |
| `org.gradle.internal.resource.ExternalResourceReadMetadataBuildOperationType` | `true` | `org.gradle.internal.resource` | `true` |
| `org.gradle.internal.resource.ExternalResourceWriteBuildOperationType` | `true` | `org.gradle.internal.resource` | `true` |
| `org.gradle.internal.resource.ExternalResourceListBuildOperationType` | `true` | `org.gradle.internal.resource` | `true` |
| `org.gradle.internal.resource.operations.ExternalResourceReadBuildOperationType` | `false` | `absent` | `false` |
| `org.gradle.internal.resource.operations.ExternalResourceReadMetadataBuildOperationType` | `false` | `absent` | `false` |

Note: on Gradle 9.8.2, the external resource build operation types live in `org.gradle.internal.resource` (inside `gradle-enterprise-operations-9.8.2.jar` and `gradle-public-api-legacy-9.8.2.jar`), not `org.gradle.internal.resource.operations`.

## Product implication

- Because public Gradle APIs do not emit per-request repository timings, transfer sizes, or HTTP status codes, real captures should report coverage as `.missing` (`"Missing — public Gradle APIs do not emit per-request network timings"`), never as zero requests.
- `Sources/GradleLensCore/Models/RepositoryDelays.swift` provides sanitized models (`RepositoryPrivacyPolicy`, `RepositoryAddressSanitizer`, `RepositoryDelayReport`, `RepositoryDelayParser`) and excludes credentials, query strings, fragments, paths, and non-allowlisted private repository hosts by default.
- Network scenarios are exercised offline with `Tests/GradleLensCoreTests/Fixtures/repo-delays-offline.json`.
