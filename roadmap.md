# GradleLens roadmap

**Goal** — After a slow or failed Gradle build, a developer can open GradleLens on their Mac, see what changed, inspect the evidence and decide what to try next.

**Next up — 5.1.** Capture a resolved graph. Integrate the tested DependencyLab approach into optional capture and history. Each checkbox describes a reviewable change with a way to verify it. Work down a section in order unless a dependency says otherwise. Link the evidence when checking off an item.

**No project changes.** Automatic capture must work without editing settings, build scripts, version catalogs or other tracked files. Keep the optional user-home init script and one-off launcher. A compiled collector, if justified, must ship locally and load through the same entry point.

| Order | Milestone | First useful result |
| --- | --- | --- |
| 1 | [Capture engine](#1-capture-engine) | See exactly what a run recorded and whether the data is complete. |
| 2 | [Cache and inputs](#2-cache-and-inputs) | Explain why a previously reused task ran again. |
| 3 | [Performance](#3-performance) | Locate a slowdown before, during or outside task execution. |
| 4 | [Tests and failures](#4-tests-and-failures) | Open a failure at the relevant test or source location. |
| 5 | [Dependencies](#5-dependencies) | Trace a changed library to the module that pulled it in. |
| 6 | [Sharing and local tools](#6-sharing-and-local-tools) | Share a reviewed subset of a run or query it locally. |

## What we have today

Project discovery, project inclusion controls, local history, task timelines, matched comparisons, regression analysis and P50/P90/P99 trends already work. The [README](README.md) describes the current experience. The [original review](docs/REVIEW_AND_ROADMAP.md) records the earlier design and its failure cases.

| Evidence | What it tells us | Where the evidence ends |
| --- | --- | --- |
| Automatic capture | Observed task span, outcomes, selected execution reasons and build work result | Client elapsed time and final exit status require the launcher. |
| Traced launcher runs | Filtered project property names, script fingerprints and references | Both runs need tracing. A changed script alone cannot establish why a task ran. |
| Gradle HTML profiles | Phase totals and selected configuration timings | A profile and a capture can describe the same invocation. Time proximity alone cannot establish identity. |
| Manually opened console or JUnit files | Configuration cache results and reasons, selected diagnostics, searchable test rows, timings and explicit retries | No durable link to a run or individual test history. |
| Workspace now | Current checkout, project structure and cache inventory | These can differ from the state at build time. |

## 1. Capture engine

- [x] **1.1 Measure the current helper.** [Baseline and proposed budget](docs/CAPTURE_BASELINE.md) for three Gradle versions. Repeat with `Scripts/test-capture.sh --benchmark` to compare absent, included and excluded modes.
- [x] **1.2 Map available evidence.** [Public API experiments](docs/CAPTURE_BASELINE.md) cover lifecycle boundaries, cache decisions, test events, configuration work and dependency resolution on all three versions in the test matrix.
  - [x] **1.2a** Check the configured start time, task edges and cache flags on first execution, reuse and restoration. [Probe results](docs/CAPTURE_BASELINE.md#public-api-probe)
  - [x] **1.2b** Verify configuration intervals and invalidation reasons across reuse. [Results from 33 builds](docs/CAPTURE_BASELINE.md#configuration-timing-and-invalidation) and [console inspection](docs/GETTING_STARTED.md#check-configuration-cache-reuse).
  - [x] **1.2c** Verify live test events, retries and failures against [TestLab](Examples/TestLab). [Probe results](docs/CAPTURE_BASELINE.md#test-executions-and-retries) and [JUnit inspection](docs/GETTING_STARTED.md#inspect-test-results).
  - [x] **1.2d** Observe local resolution without resolving unused configurations. [DependencyLab](Examples/DependencyLab) and [results from 60 builds](docs/CAPTURE_BASELINE.md#dependency-resolution).
- [x] **1.3 Version the report contract.** [Report contract](docs/REPORT_CONTRACT.md) documents run identity, sources, time units, independent `schemaVersion` and `collectorVersion` tracks and `missing`/`disabled`/`partial`/`empty`/`observed` evidence states. [Contract models](Sources/GradleLensCore/Models/ReportContract.swift), [fixtures](Tests/GradleLensCoreTests/Fixtures) and [compatibility tests](Tests/GradleLensCoreTests/ReportContractTests.swift) verify schema v2/v3 decoding, older history preservation and visible rejection of unsupported versions.
- [x] **1.4 Decide how to package the collector.** [Packaging comparison](docs/CAPTURE_BASELINE.md#collector-packaging-comparison) across three fresh Gradle homes and 273 builds shows a 360-byte Groovy bootstrap + 16 KB Java 21 JAR cuts fresh-home overhead from ~4.1 s to ~250 ms while keeping warm/reuse within budget and byte-for-byte schema v2 parity. Shipped via `gradlelens.init.gradle` and `gradlelens-collector.jar`.
- [x] **1.5 Protect invocation identity.** Verified launcher-to-event `session` UUID matching in [EventParser.swift](Sources/GradleLensCore/Services/EventParser.swift), staging trap cleanup and unwritable-inbox pass-through in [gradlelens-run.zsh](Sources/GradleLensCore/Resources/gradlelens-run.zsh), and offline Gradle checks in [identity-lab.sh](Scripts/Probes/identity-lab.sh) and [InvocationIdentityTests.swift](Tests/GradleLensCoreTests/InvocationIdentityTests.swift).
- [x] **1.6 Migrate local history.** Hardened atomic SQLite migration/save rollbacks and same-UUID moved-path updates in [BuildHistoryStore.swift](Sources/GradleLensCore/Services/BuildHistoryStore.swift), verified with [HistoryMigrationTests.swift](Tests/GradleLensCoreTests/HistoryMigrationTests.swift) covering v1/v2 reopens, stamp upgrades, rollback and source cleanup.
- [x] **1.7 Ship installation and recovery.** Transactional bootstrap + JAR install, legacy `.init.gradle.kts` upgrade, fault-injected rollback, interrupted-state repair, conflict explanations and safe removal in [CaptureScriptInstaller.swift](Sources/GradleLensCore/Services/CaptureScriptInstaller.swift), verified in [CaptureInstallerRecoveryTests.swift](Tests/GradleLensCoreTests/CaptureInstallerRecoveryTests.swift).
- [x] **1.8 Surface capture coverage.** Surfaced report/timing source, collector version, per-domain evidence states and one recovery action in [CaptureHealth.swift](Sources/GradleLensCore/Models/CaptureHealth.swift), [CaptureHealthView.swift](Sources/GradleLens/Views/CaptureHealthView.swift) and [BuildDetailView.swift](Sources/GradleLens/Views/BuildDetailView.swift), verified in [CaptureCoverageTests.swift](Tests/GradleLensCoreTests/CaptureCoverageTests.swift) and [CaptureCoverageAppTests.swift](Tests/GradleLensTests/CaptureCoverageAppTests.swift).

**Review** — Run the same project from Terminal and an IDE with the app closed. Reopen it and verify each captured invocation appears once, an excluded project produced no report and unsupported data is explained. Compare the shipped collector against 1.1.

## 2. Cache and inputs

Start 2.1 with existing reports. New fields depend on the probes and report contract in 1.2–1.3.

- [x] **2.1 Explain a reuse change.** Show previous → current task outcomes beside Gradle's execution reasons and reported `changedInputs`, separating Gradle-reported task input changes from coinciding `-P` command-line options in [BuildComparator.swift](Sources/GradleLensCore/Services/BuildComparator.swift), [BuildTrace.swift](Sources/GradleLensCore/Models/BuildTrace.swift), [BuildInsights.swift](Sources/GradleLensCore/Services/BuildInsights.swift), [BuildCompareView.swift](Sources/GradleLens/Views/BuildCompareView.swift), [BuildInsightsView.swift](Sources/GradleLens/Views/BuildInsightsView.swift) and [TraceFindingsView.swift](Sources/GradleLens/Views/TraceFindingsView.swift), verified by [ReuseExplanationTests.swift](Tests/GradleLensCoreTests/ReuseExplanationTests.swift).
- [x] **2.2 Measure cache eligibility.** Probed Gradle 9 public APIs in [cache-eligibility-lab](Scripts/Probes/cache-eligibility-lab/run-probe.sh) and [CAPTURE_BASELINE.md](docs/CAPTURE_BASELINE.md#cache-eligibility-and-operations-probes). Collected `cacheable`, `disabled`, `ineligible` and `unknown` states with allowlisted reasons in [CacheEligibility.swift](Sources/GradleLensCore/Models/CacheEligibility.swift), `GradleLensCollector.java`, [EventParser.swift](Sources/GradleLensCore/Services/EventParser.swift) and [BuildDetailView.swift](Sources/GradleLens/Views/BuildDetailView.swift), verified in [CacheEligibilityTests.swift](Tests/GradleLensCoreTests/CacheEligibilityTests.swift).
- [x] **2.3 Compare inputs.** Added controlled property and safe opt-in file fingerprint comparison (`InputFingerprinter`) distinguishing selected A/B pairs from Gradle's prior-execution history in [InputComparison.swift](Sources/GradleLensCore/Models/InputComparison.swift), [InputComparisonView.swift](Sources/GradleLens/Views/InputComparisonView.swift) and [BuildCompareView.swift](Sources/GradleLens/Views/BuildCompareView.swift), verified for change, revert and missing trace data in [InputComparisonTests.swift](Tests/GradleLensCoreTests/InputComparisonTests.swift).
- [x] **2.4 Inspect cache operations.** Probed Gradle 9 local cache APIs in [cache-operations-lab](Scripts/Probes/cache-operations-lab/README.md) (confirming per-task keys/durations remain internal-only), added [CacheOperations.swift](Sources/GradleLensCore/Models/CacheOperations.swift) with strict verifiable `CacheOriginResolver`, [CacheOperationsView.swift](Sources/GradleLens/Views/CacheOperationsView.swift), recorded local/remote fixtures and [CacheOperationsTests.swift](Tests/GradleLensCoreTests/CacheOperationsTests.swift).
- [x] **2.5 Add cache trends.** Separated task reuse from observed `hits / (hits + misses)` with coverage, sample counts and comparable-baseline estimated work savings (explicitly labeled as non-additive parallel task estimates) in [CacheTrends.swift](Sources/GradleLensCore/Models/CacheTrends.swift), [TrendMetrics.swift](Sources/GradleLensCore/Models/TrendMetrics.swift) and [TrendView.swift](Sources/GradleLens/Views/TrendView.swift), verified in [CacheTrendsTests.swift](Tests/GradleLensCoreTests/CacheTrendsTests.swift).

**Review** — Build, repeat unchanged, clean outputs, restore from cache, change one input and repeat. Point to the first task that lost reuse, the supporting evidence and the next check. Repeat without tracing to verify the explanation becomes less specific.

## 3. Performance

Use the timing contract from 1.3. Environment comparison and resource sampling can proceed independently of detailed configuration profiling.

- [x] **3.1 Account for elapsed time.** Added [ElapsedAccounting.swift](Sources/GradleLensCore/Models/ElapsedAccounting.swift) and [ElapsedAccountingView.swift](Sources/GradleLens/Views/ElapsedAccountingView.swift) (wired into [BuildDetailView.swift](Sources/GradleLens/Views/BuildDetailView.swift)), keeping client elapsed, task span and cumulative task work separate while labeling unexplained intervals. Verified with a 600 ms pre-task delay in [elapsed-accounting-lab](Scripts/Probes/elapsed-accounting-lab/run-probe.sh) and [ElapsedAccountingTests.swift](Tests/GradleLensCoreTests/ElapsedAccountingTests.swift).
- [x] **3.2 Diagnose configuration-cache reuse.** Added [ConfigurationCacheDiagnosis.swift](Sources/GradleLensCore/Models/ConfigurationCacheDiagnosis.swift) and [ConfigurationCacheView.swift](Sources/GradleLens/Views/ConfigurationCacheView.swift) (wired into [BuildDetailView.swift](Sources/GradleLens/Views/BuildDetailView.swift) and [BuildCompareView.swift](Sources/GradleLens/Views/BuildCompareView.swift)), distinguishing `reused`, `stored`, `invalidated`, `enabled`, `disabled` and `unknown` with allowlisted recorded-only invalidation reasons. Verified in [config-cache-lab](Scripts/Probes/config-cache-lab/run-probe.sh) and [ConfigurationCacheDiagnosisTests.swift](Tests/GradleLensCoreTests/ConfigurationCacheDiagnosisTests.swift).
- [x] **3.3 Attribute configuration costs.** Probed per-project, plugin and callback timings with a slow `buildSrc` convention plugin in [config-attribution-lab](Scripts/Probes/config-attribution-lab/README.md), added non-inflating nested cost models in [ConfigurationAttribution.swift](Sources/GradleLensCore/Models/ConfigurationAttribution.swift) and [ConfigurationAttributionView.swift](Sources/GradleLens/Views/ConfigurationAttributionView.swift) (wired into [BuildDetailView.swift](Sources/GradleLens/Views/BuildDetailView.swift)), and verified in [ConfigurationAttributionTests.swift](Tests/GradleLensCoreTests/ConfigurationAttributionTests.swift).
- [x] **3.4 Compare environments.** Added strict allowlist `EnvironmentSnapshot` (excluding raw JVM args and arbitrary environment variables), `EnvironmentComparator` (separating confirmed differences from partial/unobserved fields) and `EnvironmentDiffView` wired into [BuildCompareView.swift](Sources/GradleLens/Views/BuildCompareView.swift), verified in [EnvironmentComparisonTests.swift](Tests/GradleLensCoreTests/EnvironmentComparisonTests.swift).
- [x] **3.5 Add a synchronized resource timeline.** Added [ResourceTimeline.swift](Sources/GradleLensCore/Models/ResourceTimeline.swift), actor-isolated macOS [ResourceSampler.swift](Sources/GradleLensCore/Services/ResourceSampler.swift) and [ResourceTimelineView.swift](Sources/GradleLens/Views/ResourceTimelineView.swift), marking process scope, sampling interval, mid-run gaps and app-closed missing samples. Verified against a live workload in [ResourceTimelineTests.swift](Tests/GradleLensCoreTests/ResourceTimelineTests.swift).
- [x] **3.6 Extend resource coverage.** Evaluated CPU, memory, GC time, process disk I/O, aggregate network counters, memory pressure and thermal state individually with per-metric `EvidenceState` coverage, keeping daemon activity separate from machine-wide pressure/thermal state at ~0.18 ms/sample overhead in [ResourceSampler.swift](Sources/GradleLensCore/Services/ResourceSampler.swift) and [ResourceTimelineTests.swift](Tests/GradleLensCoreTests/ResourceTimelineTests.swift).
- [x] **3.7 Explain lost parallelism.** Added sweep-line overlap analysis, serialized-pair detection with verified-vs-script ordering edges and a strict complete-dependency-graph gate for critical paths in [ParallelismAnalysis.swift](Sources/GradleLensCore/Models/ParallelismAnalysis.swift) and [ParallelismView.swift](Sources/GradleLens/Views/ParallelismView.swift) (wired into [BuildDetailView.swift](Sources/GradleLens/Views/BuildDetailView.swift)), verified on the serialized Diagnosis scenario in [ParallelismAnalysisTests.swift](Tests/GradleLensCoreTests/ParallelismAnalysisTests.swift).

**Review** — Present three runs with similar elapsed regressions caused by slow configuration, longer task execution and serialized tasks. A reviewer should be able to distinguish them without reading the fixture source.

## 4. Tests and failures

Start with structured outcomes under 1.3. Collecting raw text is a separate privacy decision.

- [x] **4.1 Capture one test task.** Wired live JVM `TestListener` capture into `GradleLensPlugin.java` / `GradleLensTestListener.java` / `GradleLensCollector.java` (v0.4.0) and [EventParser.swift](Sources/GradleLensCore/Services/EventParser.swift) (`TestAttemptRecord` on `ProfileReport`, keeping `upToDate` and `fromCache` runs free of stale JUnit XML attachment). Verified across passing, skipped, failing, retried and CC-reused runs in [test-capture-lab](Scripts/Probes/test-capture-lab/run-probe.sh) and [TestCaptureTests.swift](Tests/GradleLensCoreTests/TestCaptureTests.swift).
- [x] **4.2 Build the test explorer.** Added [TestExplorer.swift](Sources/GradleLensCore/Models/TestExplorer.swift) and [TestExplorerView.swift](Sources/GradleLens/Views/TestExplorerView.swift) (wired into [BuildDetailView.swift](Sources/GradleLens/Views/BuildDetailView.swift)), opening failed runs directly at failures, filtering by module/suite/outcome, sorting by duration and keeping duplicate method names across modules distinct by `caseKey`. Verified in [TestExplorerAndHistoryTests.swift](Tests/GradleLensCoreTests/TestExplorerAndHistoryTests.swift).
- [x] **4.3 Track test history.** Added [TestHistory.swift](Sources/GradleLensCore/Models/TestHistory.swift) computing P50/P90/P99 duration percentiles, failure counts and attempt links while strictly separating within-run retry passes (`.withinRunRetry`) from inconsistent results across runs (`.inconsistentAcrossRuns`) and ignoring missing/restored runs. Verified in [TestExplorerAndHistoryTests.swift](Tests/GradleLensCoreTests/TestExplorerAndHistoryTests.swift).
- [x] **4.4 Group failures.** Added [FailureGrouping.swift](Sources/GradleLensCore/Models/FailureGrouping.swift) and [FailureGroupsView.swift](Sources/GradleLens/Views/FailureGroupsView.swift) classifying compilation, configuration, task selection, test, dependency resolution and execution failures with safe project-relative `SourceLocation` extraction, first/last seen grouping and comparison with the last matching success. Verified in [FailureGroupingTests.swift](Tests/GradleLensCoreTests/FailureGroupingTests.swift).
- [x] **4.5 Add source navigation.** Added [SourceNavigator.swift](Sources/GradleLensCore/Services/SourceNavigator.swift) and [SourceLocationButton.swift](Sources/GradleLens/Views/SourceLocationButton.swift) verifying canonical in-project paths, symlink refusal, optional SHA-256 fingerprints and line bounds with argv-safe IDE launch commands and copyable fallback location text for renamed, changed, missing or out-of-project files. Verified in [SourceNavigationTests.swift](Tests/GradleLensCoreTests/SourceNavigationTests.swift).
- [x] **4.6 Offer private diagnostics.** Added separate off-by-default opt-in controls, deterministic `DiagnosticRedactor` with preview, bounded/expiring SQLite [PrivateDiagnosticsStore.swift](Sources/GradleLensCore/Services/PrivateDiagnosticsStore.swift) with purge/removal and gated searchable line links in [PrivateDiagnostics.swift](Sources/GradleLensCore/Models/PrivateDiagnostics.swift) and [PrivateDiagnosticsSettingsView.swift](Sources/GradleLens/Views/PrivateDiagnosticsSettingsView.swift). Verified zero seeded-secret leakage in entries, raw SQLite/WAL bytes, search and exports in [PrivateDiagnosticsTests.swift](Tests/GradleLensCoreTests/PrivateDiagnosticsTests.swift).

**Review** — Start at a failed run, identify the failing test or compiler location and find the last matching success. Repeat with raw text disabled. Core failure navigation should still work.

## 5. Dependencies

Use the resolution probe from 1.2. Only observe configurations the build actually resolves. The collector must never trigger additional resolution or downloads.

- [ ] **5.1 Capture a resolved graph.** Integrate the tested [DependencyLab](Examples/DependencyLab) approach into optional capture and history. Preserve requested and selected versions per configuration, conflicts and unresolved requests. Keep missing observations distinct from empty graphs when the configuration cache is reused.
- [ ] **5.2 Explore dependency paths.** Search a captured graph and follow a library back to its requesting modules. Show selection reasons and conflicts when available. Test multiple paths to the same component.
- [ ] **5.3 Compare graphs.** Change one direct version that also changes a transitive dependency. Show additions, removals and version changes by configuration. Missing graph coverage must never appear as mass removals.
- [ ] **5.4 Profile resolution.** Separate configuration-time and execution-time resolution when measured. Test both paths and prevent double counting in the phase breakdown.
- [ ] **5.5 Investigate repository delays.** Probe request counts, durations, failures and transfer sizes. Use sanitized offline replay data for network scenarios. Exclude credentials, query strings and private repository addresses by default.

**Review** — From a slower run, identify the changed transitive library and the direct dependency that introduced it. Explain separately whether any download delay was observed.

## 6. Sharing and local tools

Build on stable run identities and the privacy controls from 4.6. Keep the normal app usable offline without configuring an integration.

- [ ] **6.1 Add searchable context.** Support local tags, approved custom fields and build triggers. Filter runs and comparisons by tag. Verify unknown trigger types remain unknown.
- [ ] **6.2 Add local deep links.** Reopen a specific run, comparison, task, test or permitted console range. Handle forgotten projects and expired evidence without launching a build or opening arbitrary paths.
- [ ] **6.3 Export a portable scan.** Preview exactly what will leave the history store. Default to a sanitized selection. Round-trip a run and comparison on another Mac without requiring the original checkout.
- [ ] **6.4 Isolate imported scans.** Validate version and size, reject malformed content and keep shared reports outside local baselines. Opening a scan must never execute code or silently access local files.
- [ ] **6.5 Prototype read-only MCP access.** Offer an opt-in local process with explicit project scope. Start with listing runs, comparing two builds and querying test outcomes. Explain what a connected client can receive. Verify revocation, denied projects and exclusion of private diagnostics.

**Review** — Share a comparison with a teammate using a file, then reproduce the same findings through a scoped local query. Confirm that neither path exposes unselected projects.

## How we decide a milestone is ready

- **Correctness.** Run [the Swift checks](Scripts/verify.sh). For capture or history changes, extend [the real Gradle suite](Scripts/test-capture.sh) and run the [CI matrix](.github/workflows/build.yml). Test both a known change and an unchanged control. Keep an example with missing data.
- **Measurement.** Record the source, units, scope and availability of each metric. Follow the [Trends guide](docs/TRENDS.md) for matching, sample sizes and percentiles. Keep estimates visually distinct from observations. If a probe fails, document the limitation and ship the supported subset.
- **User experience.** Add a short scenario to the [review checklist](docs/REVIEW_CHECKLIST.md). Start from Overview or a trend spike, reveal evidence on demand and preserve the way back. Aim for a correct first diagnosis within 30 seconds. Check keyboard navigation, VoiceOver and light and dark appearances.
- **Privacy and reliability.** Follow the [design principles](docs/PRINCIPLES.md), update [privacy disclosures](PRIVACY.md) and rerun the overhead comparison. No telemetry, required project edits or automatic Gradle launches. A collector failure must leave the build outcome unchanged.

## Scope and references

Keep the focus on Gradle developers using a Mac. Hosted scan URLs, organization-wide CI analytics, operating a remote cache, distributed or predictive test execution and support for other build systems are outside these milestones. Revisit them only if the product direction changes.

The [Build Scan overview](https://develocity.ai/product/build-scan/) and [Gradle feature guide](https://docs.develocity.ai/gradle/4.6/getting-started/) informed the feature list. The [capture experiments](docs/CAPTURE_EXPERIMENTS.md) document earlier local findings worth retesting when instrumentation changes.
