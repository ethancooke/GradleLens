# GradleLens report contract

This document defines the versioned local report contract between GradleLens capture producers, the Swift importer, SQLite history storage and read-side analyzers.

## Data path

| Stage | Components | Responsibility |
| --- | --- | --- |
| Producers | `gradlelens.init.gradle` + `gradlelens-collector.jar` (schema 2), `gradlelens-run.zsh` (schema 3), legacy init script (schema 1), Gradle `--profile` HTML | Emit local files inside the project without altering tracked project files. |
| Importer | `BuildIndexer`, `EventParser`, `LocalScanParser`, `ProfileReportParser` | Validate version, identity, units, bounds and redaction rules; normalize into `BuildDetail`. |
| Storage | `BuildHistoryStore` (`builds`, `snapshots` in `history.sqlite`) | Persist run summaries, `RunContext` JSON, normalized `ProfileReport` snapshots and index stamps transactionally. |
| Readers | `BuildComparator`, `BuildInsights`, `TrendAnalyzer`, `ProjectOverview`, `CaptureHealth`, SwiftUI views | Read normalized evidence and honor missing, disabled, partial and empty distinctions. |

Manually opened console logs and JUnit XML files (`SupportingEvidenceReader`) are read in memory only. They are never persisted as run reports or joined to stored runs.

## Independent version tracks

Report format, collector releases, index normalization and SQLite DDL evolve independently. Change only the track affected by a given change.

| Track | Location | Current value | When to change |
| --- | --- | --- | --- |
| Report schema | JSON `schemaVersion` (`ReportContract`) | `1` (legacy), `2` (automatic work), `3` (launcher envelope wrapping `2`) | Breaking wire changes or new top-level envelopes. Unsupported versions are rejected visibly as import issues. |
| Collector release | JSON optional `collectorVersion` (`ReportContract.collectorVersion`) | `"0.5.0"` | Any collector bugfix, packaging change or additive optional field. Must remain a short semver token (`<= 32` chars). |
| Normalization stamp | `BuildIndexer` snapshot stamp prefix (`ReportContract.indexStampVersion`) | `6` | When the importer derives different normalized `RunContext` or `ProfileReport` fields from the same raw file. Triggers safe in-place reimport while keeping deleted-source snapshots intact. |
| SQLite user version | `PRAGMA user_version` in `BuildHistoryStore` | `2` | Only when SQLite table DDL or row migration changes. |

Additive optional fields stay inside the current `schemaVersion` and may advance `collectorVersion`. Pre-1.3 schema v2 and v3 reports omit `collectorVersion`; they decode cleanly with `collectorVersion == nil`.

## Run identity and sources

| Source (`ReportSource`) | Wire format | Run identity (`BuildRecord.id`) | Deduplication and joining |
| --- | --- | --- | --- |
| `automatic` | Schema `2` JSON in `.gradle/gradlelens/runs/scan-<id>.json` | Execution-time UUID v4 generated inside `GradleLensCollector` (`id`). Never stored in cached `BuildServiceParameters`. | Canonical primary key in `builds`. Reusing an existing `scan_path` with a different UUID is rejected. |
| `launcher` | Schema `3` JSON in `.gradle/gradlelens/runs/scan-<session>.json` wrapping schema `2` in `events` | Nested `events.id` UUID is canonical in SQLite. The separate `GRADLELENS_SESSION` UUID isolates `.session-<session>` and is embedded in both the schema `3` envelope (`session`) and nested `events.session`. | Same canonical UUID rule as `automatic`. When `session` is present on either side, `EventParser` requires both to match; standalone schema `2` reports reject unexpected `session` fields. Pre-1.5 schema `3` reports omitting `session` on both sides remain readable. |
| `legacyScan` | Schema `1` JSON in `build/reports/gradlelens/scan-*.json` | Assigned on import (no embedded UUID). | Deduplicated by `scan_path`. Excluded from current capture health and performance baselines. |
| `profileHTML` | Gradle `--profile` HTML in `build/reports/profile/profile-*.html` | Assigned on import (no embedded UUID). | Deduplicated by `profile_path`. Never joined to JSON captures by timestamp proximity. |

## Time units and timing basis

- **Wire JSON (schemas 2 and 3):** Epoch milliseconds as signed 64-bit integers (`startMs`, `endMs`, `observedMs`).
- **Wire JSON (schema 1):** ISO-8601 timestamps and durations in seconds (`Double`).
- **HTML profiles:** Local clock timestamp and human-formatted durations parsed to seconds (`Double`).
- **Swift models and SQLite:** `Date` (epoch seconds `Double`) for timestamps and `TimeInterval` (seconds `Double`) for durations and task `startOffset`.

| Timing basis (`TimingBasis`) | Source | Meaning | Eligible for matched baselines |
| --- | --- | --- | --- |
| `client` | `launcher` (schema 3) | Client wrapper `startMs` to `endMs` around the Gradle process. | Yes (when succeeded, non-partial, no omitted options or dry-run). |
| `span` | `automatic` (schema 2) | First observed task `startMs` to last observed task `endMs`. Excludes startup, configuration and post-task client work. | Yes, compared only against other `span` runs. |
| `profile` | `profileHTML` | Gradle's reported `Total Build Time`. | No. |
| `legacy` | `legacyScan` (schema 1) or pre-v2 SQLite rows without `context` | Potentially stale cached timestamp or unverified outcome. | No. |
| `unavailable` | `automatic` (schema 2) with zero observed tasks | No task span exists; displayed as `—`. | No. |

### Validation bounds (schemas 2 and 3)

The importer rejects a report when any of the following fail:

- `schemaVersion` is missing, non-integer or outside `[1, 2, 3]`, or a schema 3 report wraps a nested `events.schemaVersion != 2`.
- `collectorVersion`, when present, fails `^[0-9]+(?:\.[0-9]+){1,2}(?:-[A-Za-z0-9.-]{1,24})?$` or exceeds 32 characters.
- `start <= 0` or `end >= 32_503_680_000_000` (year 3000 epoch ms).
- Monotonic ordering fails: `start <= firstTaskStart <= lastTaskEnd <= observedMs <= clientEnd`.
- `workers`, when present, is `<= 0`.
- `tasks.count > 100_000`, any task has `startMs > endMs`, an empty path or a duplicate task path.
- File size exceeds 32 MiB, is not a regular file, is a symlink or resolves outside the project root.

Rejected files never modify existing history and appear visibly in `IndexResult.issues`, the app's import warning banner and Capture health.

## Evidence states: missing, disabled, partial, empty and observed

GradleLens separates absent data from measured empty data across every evidence domain (`EvidenceCoverage` / `EvidenceState`):

| State (`EvidenceState`) | Meaning | Analysis rule |
| --- | --- | --- |
| `missing` | The observer did not have access to this domain (e.g., older collector, automatic run without launcher, configuration-cache reuse skipping callbacks, or a pre-1.3 row without stored coverage). | Never treat as zero, never diff as removals, never infer success or cache hits. |
| `disabled` | The feature was explicitly off or not opted in for this invocation (e.g., `--explain` tracing not enabled). | Explain how to opt in if needed; do not treat as a collector failure. |
| `partial` | Observation started but was incomplete, truncated or internally conflicting (e.g., listener exception, client exit disagreeing with work outcome, succeeded run with failed tasks or invalid trace payload). | Surface warning and withhold automatic baseline verdicts. |
| `empty` (`Observed empty`) | The observer actively ran and measured zero items (e.g., failed before tasks ran, `--explain` trace with zero properties and zero matching scripts, or a resolved configuration with zero edges). | Valid measurement of zero; distinct from `missing`. |
| `observed` | The observer actively ran and recorded non-empty data. | Available for inspection and eligible comparisons. |

### Current domain mapping

| Domain | `automatic` (schema 2) | `launcher` (schema 3) | `legacyScan` (schema 1) | `profileHTML` |
| --- | --- | --- | --- | --- |
| `clientTiming` | `missing` | `observed` (or `partial` if client exit disagrees with work outcome) | `missing` | `missing` |
| `tasks` | `observed`, `empty` (failed or dry-run with 0 tasks), or `partial` (listener error, non-dry-run success with 0 tasks or conflicting failed task) | `observed`, `empty` (failed or dry-run with 0 tasks), or `partial` (listener error, non-dry-run success with 0 tasks or conflicting failed task) | `observed` or `empty` | `observed` or `empty` |
| `trace` | `disabled` | `disabled` without `--explain`; `observed`, `empty` or `partial` when trace fields are present | `missing` | `missing` |
| `configuration` | `missing` | `missing` | `missing` | `observed` if phase/project timings present, else `missing` |
| `tests` | `observed` (live `TestListener` attempts), `empty` (test task ran with 0 cases), `partial` (capped/error) or `missing` (no test task ran, including up-to-date/restored) | `observed`, `empty`, `partial` or `missing` | `missing` | `missing` |
| `dependencies` | `disabled` by default; with `GRADLELENS_CAPTURE_DEPS=1`: `observed`, `empty` (resolved config with 0 edges), `partial` (capped) or `missing` (CC reused / no configs resolved) | Same as `automatic` | `missing` | `missing` |

## Privacy boundaries

Default capture records allowlisted build flags, bounded counts, categorized task execution reasons, filtered input/property names, relative script paths and whole-file SHA-256 fingerprints (only under `--explain`), failure exception class names and loose Git HEAD/branch refs. Raw console streams, property values, source text, exception messages, stack traces, URLs and credentials stay out of reports and SQLite snapshots. See [PRIVACY.md](../PRIVACY.md).

## Compatibility and history preservation

- **Older schema v2/v3 reports on disk:** Decoding succeeds without `collectorVersion`, `projectProperties`, `scripts`, `scriptFailed` or `changedInputs`. Missing fields remain `nil` or `missing`/`disabled` as defined above.
- **Older SQLite history (`builds.context`):** Pre-1.3 rows with `context == NULL` decode as `RunContext(basis: .legacy)`. Pre-1.3 v2 rows whose `context` JSON omits `source`, `collectorVersion` or `coverage` decode cleanly and derive `reportSource` and `effectiveCoverage` without losing saved snapshots, even after source files are deleted.
- **Future schema versions:** Any unrecognized `schemaVersion` (outer or nested inside schema 3) fails decoding with a visible `GradleLensError.io` message naming the unsupported schema version.
