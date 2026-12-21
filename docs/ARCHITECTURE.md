# GradleLens Architecture

A native macOS (Apple Silicon, macOS 14+) app. Swift 6 strict concurrency. SwiftUI-first
UI; AppKit only where SwiftUI is insufficient (app delegate, file panels, Finder reveal).

GradleLens is **offline by default**. Domain services read local files and run local
`git` commands. They never open a network connection.

## Layers

```
┌──────────────────────────────────────────────────────────────────────────┐
│ GradleLens  (executable — SwiftUI + AppKit)                              │
│   GradleLensApp · ContentView                                            │
│   Views: sidebar, build list, detail, timeline, inspector                │
│   ViewModels: AppViewModel (@Observable, @MainActor)                     │
│   Support: AppDelegate, FolderPicker, WorkspaceOpener                    │
└────────────────────────────────▲─────────────────────────────────────────┘
                                 │  async calls + Sendable value types
┌────────────────────────────────┴─────────────────────────────────────────┐
│ GradleLensCore  (library — UI-agnostic, no SwiftUI/AppKit)               │
│   Models:  GradleProject, BuildRecord, ProfileReport, GitContext, …      │
│   Actors:  BuildHistoryStore, ProjectDiscoveryService, BuildIndexer,     │
│            BuildCacheInspector, GitService                               │
│   Parsers: ProfileReportParser, ProjectStructureReader,                  │
│            IDERecentProjectsReader, GradleProjectDetector                │
│   Persistence: system SQLite 3 (Application Support/GradleLens)          │
└──────────────────────────────────────────────────────────────────────────┘
```

The split is load-bearing:

- **`GradleLensCore`** has no UI dependencies, so it is unit-testable in isolation.
  All file-system, git, Gradle, cache, and SQLite work lives here.
- **`GradleLens`** is the only target that imports `SwiftUI`/`AppKit`. It injects
  core actors into `AppViewModel` and renders the results.

## Why I/O services are actors

Approachable Concurrency (`NonisolatedNonsendingByDefault`) makes a `nonisolated async`
method inherit the caller's actor. If file I/O lived on a plain struct, a `@MainActor`
view model would run that I/O on the main thread.

Stateful and I/O-bound services are therefore `actor`s. Awaiting them from the view
model hops off the main actor. Stateless parsers (`ProfileReportParser`,
`ProjectStructureReader`) are structs and are only called from those actors.

## Run evidence

See [REPORT_CONTRACT.md](REPORT_CONTRACT.md) for the full versioned report specification (schema versions, independent collector version, run identity, time units and missing/disabled/partial/empty evidence states).

The native application imports artifacts without executing builds. The user can invoke the packaged `gradlelens-run.zsh` from a Gradle root. It passes a single init script to Gradle unless the selected home already has a matching copy. The Gradle service records [task completion events](https://docs.gradle.org/current/javadoc/org/gradle/build/event/BuildEventsListenerRegistry.html). A [dataflow action](https://docs.gradle.org/current/javadoc/org/gradle/api/flow/FlowProviders.html) delivers the work result to the service through a JDK Consumer. Capturing the script-specific class as a flow parameter broke a warm daemon switching between cache modes. Keep the concurrent-client and following blocked-output cases together when testing changes to this boundary.

| Input | Meaning |
| --- | --- |
| Schema 3, client | The launcher creates a fresh private staging directory. The helper publishes events there. The launcher wraps that payload with client start, end, exit and explicit options, then moves the result into the inbox. The launcher returns the Gradle status. |
| Schema 2, work | Standalone helper. Time is first task start to last task end or unavailable. Gradle work can finish before a final client failure. |
| Schema 1, legacy | Older JSON from `build/reports/gradlelens`. Cached timestamps can be stale. Positive results are unverified. |
| HTML | Root `build/reports/profile`. Reported total and available measurements only. The parser reads the report generator and requires a credible timestamp. |

The runtime collector creates a UUID inside the build service. Never put per-run identity or first-start time in cached service parameters. The terminal session UUID selects a staging directory. The nested event ID identifies the database record. Times are epoch milliseconds in JSON and seconds in Swift. Captured task outcomes distinguish executed, failed, skipped, no source, up-to-date and restored outputs. [Task execution reasons](https://docs.gradle.org/current/javadoc/org/gradle/tooling/events/task/TaskExecutionResult.html) are reduced to categories. Unrecognized messages carry no specific explanation. The collector only checks small Git HEAD and loose ref files. Worktrees, packed refs and dirty state can be unavailable. No Git process runs in Gradle.

The launcher records an allowlist of explicit arguments. Gradle can replay stale start parameters during configuration-cache reuse. Worker count and explicit cache/parallel options come from the command line. The activation flag alone cannot prove a cache hit. An omitted task selector makes a run ineligible. Never use properties, raw logs or stack traces as implicit workload identifiers.

## Project discovery and monitoring

`ProjectDiscoveryService` combines selected IDE recents with watched folders and deduplicates resolved roots. The interactive preview keeps changes local until Apply. Project choices and explicit exclusions live alongside history in SQLite. The stored project list minus exclusions determines which reports to index. Forgetting an indexed project records an exclusion to prevent immediate reimport. Review mode keeps the same rules in memory.

While the window is open, `ReportMonitor` checks report directory modification times about every three seconds. A full pass every 100 checks covers in-place edits. The app checks discovery sources every 20 checks. New background imports mark the project menu without switching the selected run. These are polling intervals, so app suspension and long imports can increase latency.

When the matching helper is installed, the app publishes the included canonical paths to `gradlelens/projects-v1.txt` in the Gradle user home. The collector reads it at close, outside configuration-cache state. No automatic report is created for a missing list or unlisted path. An explicit launcher session bypasses this filter. The init script still loads for the entire Gradle home.

## Index and retention

`BuildIndexer` reads root report directories and `.gradle/gradlelens/runs` on selection, refresh and activation. A size and modification stamp skips unchanged sources. The stamp is an optimization and can miss a same-size edit preserving mtime. Malformed, unsupported or oversized files surface import issues. Limits are 32 MiB per report and 100,000 task rows per new capture. HTML and JSON remain independent records even when generated together. Counts may include both.

`BuildHistoryStore` owns a SQLite connection at `~/Library/Application Support/GradleLens/history.sqlite`. A transaction migrates the earlier schema and invalidates inferred successes. Projects use absolute paths, builds have unique source paths and IDs, and snapshots store normalized task and phase JSON alongside the indexing stamp. Snapshot and summary updates commit together. A missing source leaves retained detail intact. Removing a project cascades over its index. History has no automatic expiry or 2,000-row cutoff. The current view loads the project's summaries in memory. Task inspection uses SQLite JSON traversal to retrieve the last 20 observations for an exact task and request list.

`SupportingEvidenceReader` processes an explicitly chosen UTF-8 console log or JUnit report in memory. A console file needs one completion marker. JUnit XML rejects custom entities and DTDs. Neither is automatically associated to an invocation.

## Analysis

Duration comparisons require two complete eligible successes with identical project, relative working directory, ordered requests, exclusions, time basis, recorded flags, worker limit, Gradle and JDK versions and branch. Missing fields can match other missing fields. A match cannot establish identical inputs, properties, machine state or daemon warmth. Failed candidates can use a previous matching success for investigation. The comparison hides a performance verdict when runs differ or fail. Task diffs require two nonempty unambiguous snapshots. Missing tasks are described as unobserved.

A timeline displays measured offsets relative to the first task. Span includes gaps, busy time is the interval union and work is the sum. Overlap prevents adding task deltas to predict elapsed savings. No worker assignment or critical path is inferred.

Trends use the most recent eligible success as the reference for a selected command and range. The [trend dashboard](TRENDS.md) calculates P50, P90 and P99 by linear interpolation at (n − 1) × p over individual samples per metric, both per calendar interval and across the selected range. Profile measurements have a separate descriptive distribution. Only an eligible latest run receives a delta against 5–20 earlier matched successes, excluding itself. The failure rate uses known outcomes in the selection. Counts and exclusions remain visible.

## Concurrency model

- **The app target defaults to `@MainActor` isolation** (Swift 6.2 `defaultIsolation`).
  `GradleLensCore` stays nonisolated.
- **Approachable Concurrency** is on for every target.
- **Actors own mutable state** (the SQLite handle, in-flight I/O).
- **Models are `Sendable` value types.**
- **View models are `@MainActor @Observable`.** Dependencies are injected via `init`.
- **No global mutable state.** No singletons.

## Distribution shape

The shipped app is **non-sandboxed + hardened runtime**, signed with a Developer ID
and notarized for direct distribution. `Scripts/release.sh` builds the release
binary, hand-assembles the `.app`, signs it, and packages a `.dmg`/`.zip`. See
[RELEASING.md](RELEASING.md).

Non-sandboxing is required for v1 so the app can read `~/.gradle` and arbitrary
project trees the user opens, without a network entitlement.

## Extension points

- Richer local scan files from a companion Gradle plugin (write JSON next to
  profile reports; extend `BuildIndexer` to ingest them).
- File-system watchers for live profile import.
- Configuration-cache / build-operation traces as additional local artifacts.
- Extra library targets beside `GradleLensCore` if a subsystem grows; keep them
  UI-agnostic.

### Optional script tracing

The current schema adds optional task input names to task snapshots. The launcher accepts `--explain` before the Gradle executable. It stages filtered command-line property names per invocation so configuration-cache reuse cannot replay a previous invocation's names. The collector reads them at close. The data supports investigation and does not partition performance cohorts. Ordinary captures and older reports can lack this evidence.

Tracing fingerprints conventional root settings and root or module build scripts on disk at completion. Module candidates come from task paths, up to 32 directories including the root. Each regular script is limited to 256 KiB with a combined 1 MiB budget. A best-effort scanner extracts up to 128 literal property and ordering references per script. It does not parse the full language or execute the script. Rule comparisons count occurrences of a method and target, ignoring line moves. A changed fingerprint alone is evidence of different file contents. A reference cannot prove which conditions ran or whether the file changed during execution.

Only **View source** reads nearby lines for display. It requires a conventional in-project path and a matching SHA-256 fingerprint. The SQLite snapshots contain metadata only. See [privacy](../PRIVACY.md) for the collected fields.
