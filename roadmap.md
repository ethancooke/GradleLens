# GradleLens roadmap

**Goal** — After a slow or failed Gradle build, a developer can open GradleLens on their Mac, see what changed, inspect the evidence and decide what to try next.

**Release on hold after review of `cf0010e`.** The six original milestones produced working components. The combined app still breaks some unrelated builds, can hide a test failure and can export a private path. Start with **7.1**. Keep the original IDs when finishing existing work.

**How to read this list.** Work in document order within the requested scope. Check each item's prerequisites and its milestone review. The [planner](docs/AGENT_WORKFLOWS.md) can print the first unblocked item. Readiness still depends on the checkout and available evidence.

| State | Meaning |
| --- | --- |
| Open | Proposed work or a known defect. |
| Implemented | A component or experiment exists. The full workflow is still missing. |
| Integrated | The shipping path connects the components. Acceptance evidence is incomplete or a regression remains. |
| Verified `[x]` | The stated outcome passed on the combined tree. A checked experiment proves only the experiment. |

Only the integrator checks a box after recording [repeatable evidence](#how-we-decide-a-milestone-is-ready). Unchecked entries name the remaining work. A milestone also needs its review scenario.

**No project changes.** Keep the optional user-home bootstrap, bundled collector and one-off launcher. Ordinary adoption requires no tracked Gradle project edits, network service or project plugin.

## 7. Release blockers and integration

The review passed 292 Swift tests with the fixture inputs supplied, the 15 local CI scenarios on JDK 21 and ten additional Gradle labs. The following counterexamples survived those checks. Reproduce them in disposable projects and commit regression tests with each fix. Old scratch reports are unnecessary.

### P0 · Protect builds, diagnoses and shared data

- [ ] **7.1 Keep excluded and incompatible builds working.** Open. [The bootstrap](Sources/GradleLensCore/Resources/gradlelens.init.gradle#L20) loads a Java 21 class before checking inclusion. On JDK 17, offline `help` in an excluded project exited 0 without the helper and 1 with it on Gradle 9.7.0, 9.7.1 and 9.8.2. Guard compatibility before loading. Compare clean, included and excluded homes on JDK 17 and 21 with working, missing and damaged collectors. Preserve exit codes and outputs for success and intentional failure. Expect zero excluded reports and one per supported included invocation. Explain skipped capture in Capture health.
- [ ] **7.2 Preserve independent test failures.** Open. Extend [TestLab](Examples/TestLab) with distinct JUnit suites `shop` and `orders` using the same task, class and method. Fail the first and pass the second. Gradle recorded two tests and one failure. The explorer reported one retry pass and zero failures. Fix [collection](Scripts/Probes/packaging-lab/src/com/gradlelens/collector/GradleLensCollector.java), [identity](Sources/GradleLensCore/Models/TestExecution.swift) and [grouping](Sources/GradleLensCore/Models/TestExplorer.swift) together. Require positive retry evidence. Prove genuine retries, ambiguous repeats, partial coverage, old snapshots and restored tasks across indexing, restart, explorer, history, links and queries.
- [ ] **7.3 Stop private paths leaving a scan.** Open. A dummy absolute checkout path in a test name survived [default export](Sources/GradleLensCore/Services/PortableScanExporter.swift) and reimport. Omit or sanitize sensitive nested fields. Seed dummy paths and credentials in suite, test, task, profile, graph and tag labels. Check preview, serialized bytes, decoded fields and reimport for single runs and comparisons. Preserve safe labels. Recheck [privacy claims](PRIVACY.md) before exposing sharing.

### P1 · Verify the product people use

- [ ] **7.4 Exercise the bundled collector in CI.** Requires 7.1, 7.2. Run [live tests](Scripts/Probes/test-capture-lab/run-probe.sh) and [live graphs](Scripts/Probes/dependency-capture-lab/run-probe.sh) alongside the [existing experiments](.github/workflows/build.yml). Add compatibility controls and compare rebuilt collector class contents with the bundled JAR. Fail required jobs on missing fixtures, skipped assertions or zero matching tests. Prove that omitting an input fails the job.
- [ ] **7.5 Make run details lead with the diagnosis.** Requires 7.2. From Overview or a trend spike, show one finding, its magnitude or failure, evidence limits and one next check. Group supporting sections behind disclosure. Keep the selected run, comparison direction, filters and return route across refresh. Time a fresh reader on Diagnosis, a failed run and a run with missing evidence. Target a correct first decision in 30 seconds.

The original items below retain their IDs. Finish the **unchecked** workflows and [release checks](#release-checks) before expanding the [feature backlog](#8-new-feature-proposals). Coordinate shared views, the collector JAR and index changes under one owner.

| Area | Milestone | First useful result |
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
| Bundled test listener | Live JVM test events and results | Repeated identities need 7.2. Restored outputs are not new executions. |
| Opt-in dependency observation | Selected and requested components for observed configurations | Configuration reuse can skip callbacks. Missing graphs cannot establish removals. |
| Workspace now | Current checkout, project structure and cache inventory | These can differ from the state at build time. |

## 1. Capture engine

- [x] **1.1 Measure the current helper.** [Baseline and proposed budget](docs/CAPTURE_BASELINE.md) for three Gradle versions. Repeat with `Scripts/test-capture.sh --benchmark` to compare absent, included and excluded modes.
- [x] **1.2 Map available evidence.** [Public API experiments](docs/CAPTURE_BASELINE.md) cover lifecycle boundaries, cache decisions, test events, configuration work and dependency resolution on all three versions in the test matrix.
  - [x] **1.2a** Check the configured start time, task edges and cache flags on first execution, reuse and restoration. [Probe results](docs/CAPTURE_BASELINE.md#public-api-probe)
  - [x] **1.2b** Verify configuration intervals and invalidation reasons across reuse. [Results from 33 builds](docs/CAPTURE_BASELINE.md#configuration-timing-and-invalidation) and [console inspection](docs/GETTING_STARTED.md#check-configuration-cache-reuse).
  - [x] **1.2c** Verify live test events, retries and failures against [TestLab](Examples/TestLab). [Probe results](docs/CAPTURE_BASELINE.md#test-executions-and-retries) and [JUnit inspection](docs/GETTING_STARTED.md#inspect-test-results).
  - [x] **1.2d** Observe local resolution without resolving unused configurations. [DependencyLab](Examples/DependencyLab) and [results from 60 builds](docs/CAPTURE_BASELINE.md#dependency-resolution).
- [x] **1.3 Version the report contract.** [Report contract](docs/REPORT_CONTRACT.md) documents run identity, sources, time units, independent `schemaVersion` and `collectorVersion` tracks and `missing`/`disabled`/`partial`/`empty`/`observed` evidence states. [Contract models](Sources/GradleLensCore/Models/ReportContract.swift), [fixtures](Tests/GradleLensCoreTests/Fixtures) and [compatibility tests](Tests/GradleLensCoreTests/ReportContractTests.swift) verify schema v2/v3 decoding, older history preservation and visible rejection of unsupported versions.
- [x] **1.4 Decide how to package the collector.** [Packaging comparison](docs/CAPTURE_BASELINE.md#collector-packaging-comparison) across three fresh Gradle homes and 273 builds shows the measured Groovy bootstrap and Java 21 JAR cuts fresh-home overhead from ~4.1 s to ~250 ms while keeping warm/reuse within budget and byte-for-byte schema v2 parity. Shipped via `gradlelens.init.gradle` and `gradlelens-collector.jar`.
- [x] **1.5 Protect invocation identity.** Verified launcher-to-event `session` UUID matching in [EventParser.swift](Sources/GradleLensCore/Services/EventParser.swift), staging trap cleanup and unwritable-inbox pass-through in [gradlelens-run.zsh](Sources/GradleLensCore/Resources/gradlelens-run.zsh), and offline Gradle checks in [identity-lab.sh](Scripts/Probes/identity-lab.sh) and [InvocationIdentityTests.swift](Tests/GradleLensCoreTests/InvocationIdentityTests.swift).
- [x] **1.6 Migrate local history.** Hardened atomic SQLite migration/save rollbacks and same-UUID moved-path updates in [BuildHistoryStore.swift](Sources/GradleLensCore/Services/BuildHistoryStore.swift), verified with [HistoryMigrationTests.swift](Tests/GradleLensCoreTests/HistoryMigrationTests.swift) covering v1/v2 reopens, stamp upgrades, rollback and source cleanup.
- [ ] **1.7 Ship installation and recovery.** Integrated. Requires 7.1. In a temporary home, use the packaged app to upgrade a recognized helper, interrupt and repair an install, preserve an unknown file and remove only the recognized pair. Verify a second install and an excluded sibling project.
  - Existing work · [CaptureScriptInstaller](Sources/GradleLensCore/Services/CaptureScriptInstaller.swift) · [CaptureInstallerRecoveryTests](Tests/GradleLensCoreTests/CaptureInstallerRecoveryTests.swift)
- [ ] **1.8 Surface capture coverage.** Integrated. Requires 7.1. From a missing run, check the home, inclusion and available runtime evidence. Verify one useful recovery action for each observable cause and an honest unknown when the daemon JVM cannot be identified.
  - Existing work · [CaptureHealth](Sources/GradleLensCore/Models/CaptureHealth.swift) · [CaptureHealthView](Sources/GradleLens/Views/CaptureHealthView.swift) · [BuildDetailView](Sources/GradleLens/Views/BuildDetailView.swift) · [CaptureCoverageTests](Tests/GradleLensCoreTests/CaptureCoverageTests.swift) · [CaptureCoverageAppTests](Tests/GradleLensTests/CaptureCoverageAppTests.swift)

**Review** — Run the same project from Terminal and an IDE with the app closed. Reopen it and verify each captured invocation appears once, an excluded project produced no report and unsupported data is explained. Compare the shipped collector against 1.1.

## 2. Cache and inputs

Start 2.1 with existing reports. New fields depend on the probes and report contract in 1.2–1.3.

- [x] **2.1 Explain a reuse change.** Show previous → current task outcomes beside Gradle's execution reasons and reported `changedInputs`, separating Gradle-reported task input changes from coinciding `-P` command-line options in [BuildComparator.swift](Sources/GradleLensCore/Services/BuildComparator.swift), [BuildTrace.swift](Sources/GradleLensCore/Models/BuildTrace.swift), [BuildInsights.swift](Sources/GradleLensCore/Services/BuildInsights.swift), [BuildCompareView.swift](Sources/GradleLens/Views/BuildCompareView.swift), [BuildInsightsView.swift](Sources/GradleLens/Views/BuildInsightsView.swift) and [TraceFindingsView.swift](Sources/GradleLens/Views/TraceFindingsView.swift), verified by [ReuseExplanationTests.swift](Tests/GradleLensCoreTests/ReuseExplanationTests.swift).
- [ ] **2.2 Measure cache eligibility.** Integrated. Check the displayed eligibility and reason against restored, disabled and unknown cases after configuration reuse. Never derive a miss from an executed task.
  - Existing work · [cache-eligibility-lab](Scripts/Probes/cache-eligibility-lab/run-probe.sh) · [CAPTURE_BASELINE.md](docs/CAPTURE_BASELINE.md#cache-eligibility-and-operations-probes) · [CacheEligibility](Sources/GradleLensCore/Models/CacheEligibility.swift) · [EventParser](Sources/GradleLensCore/Services/EventParser.swift) · [BuildDetailView](Sources/GradleLens/Views/BuildDetailView.swift) · [CacheEligibilityTests](Tests/GradleLensCoreTests/CacheEligibilityTests.swift)
- [ ] **2.3 Compare inputs.** Integrated for script traces. Connect opt-in file selection to `InputFingerprinter` at capture time for both builds. Change and revert a file, remove one snapshot and reverse A/B. Distinguish pair differences from Gradle's earlier execution history.
  - Existing work · [InputComparison](Sources/GradleLensCore/Models/InputComparison.swift) · [InputComparisonView](Sources/GradleLens/Views/InputComparisonView.swift) · [BuildCompareView](Sources/GradleLens/Views/BuildCompareView.swift) · [InputComparisonTests](Tests/GradleLensCoreTests/InputComparisonTests.swift)
- [ ] **2.4 Inspect cache operations.** Implemented. Trace a supported operation source into run detail. Show unknown origin, key and duration when absent. If only internal APIs can supply them, document the unsupported fields and verify the limited path with real data. Never populate the UI with lab records.
  - Existing work · [cache-operations-lab](Scripts/Probes/cache-operations-lab/README.md) · [CacheOperations](Sources/GradleLensCore/Models/CacheOperations.swift) · [CacheOperationsView](Sources/GradleLens/Views/CacheOperationsView.swift) · [CacheOperationsTests](Tests/GradleLensCoreTests/CacheOperationsTests.swift)
- [ ] **2.5 Add cache trends.** Integrated. Check P50/P90/P99, counts and estimated work savings on a matched cohort against independent arithmetic. In ordinary schema 2/3 captures, show reuse and withhold hit rate because misses are unavailable.
  - Existing work · [CacheTrends](Sources/GradleLensCore/Models/CacheTrends.swift) · [TrendMetrics](Sources/GradleLensCore/Models/TrendMetrics.swift) · [TrendView](Sources/GradleLens/Views/TrendView.swift) · [CacheTrendsTests](Tests/GradleLensCoreTests/CacheTrendsTests.swift)

**Review** — Build, repeat unchanged, clean outputs, restore from cache, change one input and repeat. Point to the first task that lost reuse, the supporting evidence and the next check. Repeat without tracing to verify the explanation becomes less specific.

## 3. Performance

Use the timing contract from 1.3. Environment comparison and resource sampling can proceed independently of detailed configuration profiling.

- [ ] **3.1 Account for elapsed time.** Integrated. Check the delayed pre-task fixture in run detail and compare. Reconcile client time, task span, gaps and overlap. Unobserved intervals must stay unexplained.
  - Existing work · [ElapsedAccounting](Sources/GradleLensCore/Models/ElapsedAccounting.swift) · [ElapsedAccountingView](Sources/GradleLens/Views/ElapsedAccountingView.swift) · [BuildDetailView](Sources/GradleLens/Views/BuildDetailView.swift) · [elapsed-accounting-lab](Scripts/Probes/elapsed-accounting-lab/run-probe.sh) · [ElapsedAccountingTests](Tests/GradleLensCoreTests/ElapsedAccountingTests.swift)
- [ ] **3.2 Diagnose configuration-cache reuse.** Integrated for flags only. Connect recorded verdicts to detail and comparison with explicit provenance. Replay stored, reused and invalidated builds. With flags alone show enabled or unknown. A manually opened log stays separate without verified identity.
  - Existing work · [ConfigurationCacheDiagnosis](Sources/GradleLensCore/Models/ConfigurationCacheDiagnosis.swift) · [ConfigurationCacheView](Sources/GradleLens/Views/ConfigurationCacheView.swift) · [BuildDetailView](Sources/GradleLens/Views/BuildDetailView.swift) · [BuildCompareView](Sources/GradleLens/Views/BuildCompareView.swift) · [config-cache-lab](Scripts/Probes/config-cache-lab/run-probe.sh) · [ConfigurationCacheDiagnosisTests](Tests/GradleLensCoreTests/ConfigurationCacheDiagnosisTests.swift)
- [ ] **3.3 Attribute configuration costs.** Integrated for profile data. Show a slow project from a real profile, distinguish missing plugin or callback timing, and demonstrate that nested work is counted once.
  - Existing work · [config-attribution-lab](Scripts/Probes/config-attribution-lab/README.md) · [ConfigurationAttribution](Sources/GradleLensCore/Models/ConfigurationAttribution.swift) · [ConfigurationAttributionView](Sources/GradleLens/Views/ConfigurationAttributionView.swift) · [BuildDetailView](Sources/GradleLens/Views/BuildDetailView.swift) · [ConfigurationAttributionTests](Tests/GradleLensCoreTests/ConfigurationAttributionTests.swift)
- [ ] **3.4 Compare environments.** Integrated. Change one recorded worker option, compare both directions and repeat with a missing JVM field. Keep unrecorded environment details unknown and raw JVM arguments private.
  - Existing work · [BuildCompareView](Sources/GradleLens/Views/BuildCompareView.swift) · [EnvironmentComparisonTests](Tests/GradleLensCoreTests/EnvironmentComparisonTests.swift)
- [ ] **3.5 Add a synchronized resource timeline.** Implemented. Connect opt-in sampling to an identified build process and run timeline. Align clocks, stop on completion and reopen the snapshot. Test concurrent builds, a mid-run gap and an app-closed run.
  - Existing work · [ResourceTimeline](Sources/GradleLensCore/Models/ResourceTimeline.swift) · [ResourceSampler](Sources/GradleLensCore/Services/ResourceSampler.swift) · [ResourceTimelineView](Sources/GradleLens/Views/ResourceTimelineView.swift) · [ResourceTimelineTests](Tests/GradleLensCoreTests/ResourceTimelineTests.swift)
- [ ] **3.6 Extend resource coverage.** Implemented. Requires 3.5. Verify every displayed series against a controlled workload. Label process and machine scope separately. Show missing samples and unsupported metrics explicitly. Measure overhead with sampling on and off.
  - Existing work · [ResourceSampler](Sources/GradleLensCore/Services/ResourceSampler.swift) · [ResourceTimelineTests](Tests/GradleLensCoreTests/ResourceTimelineTests.swift)
- [ ] **3.7 Explain lost parallelism.** Integrated. Use Isolate and RuleChange to distinguish lost overlap from proven ordering. Check the timeline and comparison agree. Withhold critical paths without a complete graph.
  - Existing work · [ParallelismAnalysis](Sources/GradleLensCore/Models/ParallelismAnalysis.swift) · [ParallelismView](Sources/GradleLens/Views/ParallelismView.swift) · [BuildDetailView](Sources/GradleLens/Views/BuildDetailView.swift) · [ParallelismAnalysisTests](Tests/GradleLensCoreTests/ParallelismAnalysisTests.swift)

**Review** — Present three runs with similar elapsed regressions caused by slow configuration, longer task execution and serialized tasks. A reviewer should be able to distinguish them without reading the fixture source.

## 4. Tests and failures

Start with structured outcomes under 1.3. Collecting raw text is a separate privacy decision.

- [ ] **4.1 Capture one test task.** Integrated. Requires 7.2. Verify the bundled listener on independent same-name cases, real retries, skipped tests and restored tasks. Replay the indexed records after deleting source reports.
  - Existing work · [EventParser](Sources/GradleLensCore/Services/EventParser.swift) · [test-capture-lab](Scripts/Probes/test-capture-lab/run-probe.sh) · [TestCaptureTests](Tests/GradleLensCoreTests/TestCaptureTests.swift)
- [ ] **4.2 Build the test explorer.** Integrated. Requires 4.1. Open the failed run from Runs, verify suite-specific counts against JUnit, filter to the failure and return. Never show an all-clear when outcomes are unknown or partial.
  - Existing work · [TestExplorer](Sources/GradleLensCore/Models/TestExplorer.swift) · [TestExplorerView](Sources/GradleLens/Views/TestExplorerView.swift) · [BuildDetailView](Sources/GradleLens/Views/BuildDetailView.swift) · [TestExplorerAndHistoryTests](Tests/GradleLensCoreTests/TestExplorerAndHistoryTests.swift)
- [ ] **4.3 Track test history.** Implemented. Requires 4.2. Pass matched history into the explorer instead of the empty default. Show sample counts, P50/P90/P99, failure frequency and links to individual attempts. Separate retry passes from inconsistent outcomes across runs. Exclude restores.
  - Existing work · [TestHistory](Sources/GradleLensCore/Models/TestHistory.swift) · [TestExplorerAndHistoryTests](Tests/GradleLensCoreTests/TestExplorerAndHistoryTests.swift)
- [ ] **4.4 Group failures.** Implemented. Requires 4.2. Connect grouped failures to run history, first and last occurrence and the last comparable success. Exercise test and non-test failures with private text disabled.
  - Existing work · [FailureGrouping](Sources/GradleLensCore/Models/FailureGrouping.swift) · [FailureGroupsView](Sources/GradleLens/Views/FailureGroupsView.swift) · [FailureGroupingTests](Tests/GradleLensCoreTests/FailureGroupingTests.swift)
- [ ] **4.5 Add source navigation.** Implemented. Requires 4.4. Link a failure to a verified project-relative source line. Check changed, missing, symlinked and external paths. Offer copyable safe context when opening is unavailable.
  - Existing work · [SourceNavigator](Sources/GradleLensCore/Services/SourceNavigator.swift) · [SourceLocationButton](Sources/GradleLens/Views/SourceLocationButton.swift) · [SourceNavigationTests](Tests/GradleLensCoreTests/SourceNavigationTests.swift)
- [ ] **4.6 Offer private diagnostics.** Implemented. Requires 7.3. Connect category consent, preview, redaction, search, expiry and deletion to Settings and Runs. With dummy secrets, inspect SQLite, WAL, search and export after opt-in, revocation and purge. Keep all raw capture off by default.
  - Existing work · [PrivateDiagnosticsStore](Sources/GradleLensCore/Services/PrivateDiagnosticsStore.swift) · [PrivateDiagnostics](Sources/GradleLensCore/Models/PrivateDiagnostics.swift) · [PrivateDiagnosticsSettingsView](Sources/GradleLens/Views/PrivateDiagnosticsSettingsView.swift) · [PrivateDiagnosticsTests](Tests/GradleLensCoreTests/PrivateDiagnosticsTests.swift)

**Review** — Start at a failed run, identify the failing test or compiler location and find the last matching success. Repeat with raw text disabled. Core failure navigation should still work.

## 5. Dependencies

Use the resolution probe from 1.2. Only observe configurations the build actually resolves. The collector must never trigger additional resolution or downloads.

- [x] **5.1 Capture a resolved graph.** Wired optional passive `incoming.afterResolve` graph capture (`GRADLELENS_CAPTURE_DEPS=1`) into `GradleLensPlugin.java`, `GradleLensDependencyObserver.java`, `GradleLensCollector.java` (v0.5.0, `indexStampVersion` 6) and [EventParser.swift](Sources/GradleLensCore/Services/EventParser.swift), preserving requested/selected versions, conflicts, allowlisted selection reasons and unresolved requests while keeping CC-reused `.missing` distinct from observed `.empty` and leaving unused configurations untouched. Verified in [dependency-capture-lab](Scripts/Probes/dependency-capture-lab/run-probe.sh) and [DependencyCaptureTests.swift](Tests/GradleLensCoreTests/DependencyCaptureTests.swift).
- [ ] **5.2 Explore dependency paths.** Integrated. Explain `GRADLELENS_CAPTURE_DEPS=1` in Capture a run. Navigate from a conflict to every requesting module and back. Distinguish disabled capture, observed empty and missing callbacks on reuse.
  - Existing work · [DependencyExplorer](Sources/GradleLensCore/Models/DependencyExplorer.swift) · [DependencyExplorerView](Sources/GradleLens/Views/DependencyExplorerView.swift) · [BuildDetailView](Sources/GradleLens/Views/BuildDetailView.swift) · [DependencyExplorerTests](Tests/GradleLensCoreTests/DependencyExplorerTests.swift)
- [ ] **5.3 Compare graphs.** Implemented. Requires 5.2. Add graph changes to Compare. Change DependencyLab's catalog version, trace the selected transitive change to its direct request, swap A/B and repeat with one unobserved graph. Expect no invented removals.
  - Existing work · [DependencyComparison](Sources/GradleLensCore/Models/DependencyComparison.swift) · [DependencyComparisonView](Sources/GradleLens/Views/DependencyComparisonView.swift) · [DependencyComparisonTests](Tests/GradleLensCoreTests/DependencyComparisonTests.swift)
- [ ] **5.4 Profile resolution.** Integrated for profiles. Verify phase, units and total against a real profile. A graph alone cannot supply resolution duration.
  - Existing work · [resolution-profile-lab](Scripts/Probes/resolution-profile-lab/run-probe.sh) · [ResolutionProfile](Sources/GradleLensCore/Models/ResolutionProfile.swift) · [ResolutionProfileView](Sources/GradleLens/Views/ResolutionProfileView.swift) · [BuildDetailView](Sources/GradleLens/Views/BuildDetailView.swift) · [ResolutionProfileTests](Tests/GradleLensCoreTests/ResolutionProfileTests.swift)
- [ ] **5.5 Investigate repository delays.** Implemented. Requires 5.4. Connect sanitized repository evidence only where available. Distinguish observed download delays from total resolution time. On an offline run with no such source, explain the gap and expose no private endpoints.
  - Existing work · [repository-delay-lab](Scripts/Probes/repository-delay-lab/README.md) · [RepositoryDelays](Sources/GradleLensCore/Models/RepositoryDelays.swift) · [RepositoryDelaysView](Sources/GradleLens/Views/RepositoryDelaysView.swift) · [repo-delays-offline.json](Tests/GradleLensCoreTests/Fixtures/repo-delays-offline.json) · [RepositoryDelaysTests](Tests/GradleLensCoreTests/RepositoryDelaysTests.swift)

**Review** — From a slower run, identify the changed transitive library and the direct dependency that introduced it. Explain separately whether any download delay was observed.

## 6. Sharing and local tools

Build on stable run identities. Keep private diagnostics out of shared data. Console links depend on 4.6. Keep the normal app usable offline without configuring an integration.

- [ ] **6.1 Add searchable context.** Implemented. Connect approved tags and trigger filters to Runs and Compare. Verify filtering after reopening, unknown triggers and deletion when forgetting a project.
  - Existing work · [BuildContextMetadata](Sources/GradleLensCore/Models/BuildContextMetadata.swift) · [BuildContextStore](Sources/GradleLensCore/Services/BuildContextStore.swift) · [BuildContextView](Sources/GradleLens/Views/BuildContextView.swift) · [SearchableContextTests](Tests/GradleLensCoreTests/SearchableContextTests.swift)
- [ ] **6.2 Add local deep links.** Implemented. Requires 7.2. Register the scheme in the packaged app and route cold and warm opens to the selected run, pair, task or test. Reject malformed URLs, forgotten projects and expired evidence. Gate console ranges on consent and retention.
  - Existing work · [DeepLink](Sources/GradleLensCore/Models/DeepLink.swift) · [DeepLinkRouter](Sources/GradleLensCore/Services/DeepLinkRouter.swift) · [DeepLinkTests](Tests/GradleLensCoreTests/DeepLinkTests.swift)
- [ ] **6.3 Export a portable scan.** Implemented. Requires 7.3. Add export actions to Runs and Compare. Confirm the exact sanitized selection in preview. Exercise cancel, write failure and a successful file round trip.
  - Existing work · [PortableScan](Sources/GradleLensCore/Models/PortableScan.swift) · [PortableScanExporter](Sources/GradleLensCore/Services/PortableScanExporter.swift) · [PortableScanExportView](Sources/GradleLens/Views/PortableScanExportView.swift) · [PortableScanExportTests](Tests/GradleLensCoreTests/PortableScanExportTests.swift)
- [ ] **6.4 Isolate imported scans.** Implemented. Requires 6.3. Add an Open action for shared files. Reproduce the comparison in a read-only workspace without affecting history or baselines. Reject oversized, malformed and linked inputs without opening referenced paths.
  - Existing work · [PortableScanImporter](Sources/GradleLensCore/Services/PortableScanImporter.swift) · [ImportedScanView](Sources/GradleLens/Views/ImportedScanView.swift) · [PortableScanIsolationTests](Tests/GradleLensCoreTests/PortableScanIsolationTests.swift)
- [ ] **6.5 Prototype read-only MCP access.** Implemented as an in-process prototype. Requires 7.2, 7.3. Connect Settings to an explicit local-only client session. Prove allowlisted queries with a real client, denied cross-project requests and revocation during an in-flight query. Keep disabled by default. No network listener or private diagnostics.
  - Existing work · [MCPAccessPolicy](Sources/GradleLensCore/Models/MCPAccessPolicy.swift) · [LocalMCPServer](Sources/GradleLensCore/Services/LocalMCPServer.swift) · [MCPAccessSettingsView](Sources/GradleLens/Views/MCPAccessSettingsView.swift) · [LocalMCPTests](Tests/GradleLensCoreTests/LocalMCPTests.swift) · [Milestone6ReviewTests](Tests/GradleLensCoreTests/Milestone6ReviewTests.swift)

**Review** — Share a comparison with a teammate using a file, then reproduce the same findings through a scoped local query. Confirm that neither path exposes unselected projects.

## Release checks

- [ ] **7.6 Verify the packaged employee workflow.** Requires 1.7, 1.8, 7.4, 7.5. Use disposable homes on a clean Mac. Discover two projects, include one, run from Terminal and the IDE with GradleLens closed, reopen and verify one record per included invocation. Check upgrade, uninstall, permissions and recovery. Record OS, architecture, Gradle, daemon JVM and signing status separately.
- [ ] **7.7 Audit the combined release.** Requires 7.3, 7.6. Repeat each shipped milestone's review with no hints. Test keyboard traversal, VoiceOver, dark and light appearances and compact windows. Measure overhead on BuildLab and a representative Android project with consent. Reconcile README, privacy, checklist and roadmap with reachable behavior. List deferred features explicitly and keep the release on hold for any outstanding blocker.

## 8. New feature proposals

These are proposed follow-ups after integration. Validate each decision with a user before expanding the scope. Keep the analysis local and use existing evidence first.

- [ ] **8.1 Find the first slow run.** Requires 7.7. From a P90 spike, show the earliest sustained change in a matched series and the nearest earlier typical build. Link to the contributing runs with sample size and exclusions. A single outlier or changed command must not trigger a sustained regression.
- [ ] **8.2 Pin a known-good baseline.** Requires 7.7. Save a project-local reference to a successful run and compare later runs against it. Preserve the automatic baseline as a separate choice. Reopen, change branches and forget the project. Explain incompatible or missing references.
- [ ] **8.3 Verify whether a fix helped.** Requires 8.2. Compare matched before and after sets for a suspected fix. Show elapsed and task distributions, sample counts and changed settings. Use the serial and restored Isolate cases plus an unchanged control. Withhold conclusions for small or incomparable samples.
- [ ] **8.4 Surface recurring test failures in Trends.** Requires 4.3, 7.7. Rank tests by failed runs out of observed executions and show duration percentiles. Drill into the exact attempts and return to the same filters. A cached test task must never improve the pass rate.

## How we decide a milestone is ready

Use the [shared acceptance record](docs/AGENT_WORKFLOWS.md#acceptance-record) for combined verification. Include the revision, route, real source, observed result, unchanged control, missing evidence case and checks that did not run. Keep proof reproducible from tracked fixtures or instructions.


- **Correctness.** Run [the Swift checks](Scripts/verify.sh). For capture or history changes, extend [the real Gradle suite](Scripts/test-capture.sh) and run the [CI matrix](.github/workflows/build.yml). Test both a known change and an unchanged control. Keep an example with missing data.
- **Measurement.** Record the source, units, scope and availability of each metric. Follow the [Trends guide](docs/TRENDS.md) for matching, sample sizes and percentiles. Keep estimates visually distinct from observations. If a probe fails, document the limitation and ship the supported subset.
- **User experience.** Add a short scenario to the [review checklist](docs/REVIEW_CHECKLIST.md). Start from Overview or a trend spike, reveal evidence on demand and preserve the way back. Aim for a correct first diagnosis within 30 seconds. Check keyboard navigation, VoiceOver and light and dark appearances.
- **Privacy and reliability.** Follow the [design principles](docs/PRINCIPLES.md), update [privacy disclosures](PRIVACY.md) and rerun the overhead comparison. No telemetry, required project edits or automatic Gradle launches. A collector failure must leave the build outcome unchanged.

## Scope and references

Keep the focus on Gradle developers using a Mac. Hosted scan URLs, organization-wide CI analytics, operating a remote cache, distributed or predictive test execution and support for other build systems are outside these milestones. Revisit them only if the product direction changes.

The [Build Scan overview](https://develocity.ai/product/build-scan/) and [Gradle feature guide](https://docs.develocity.ai/gradle/4.6/getting-started/) informed the feature list. The [capture experiments](docs/CAPTURE_EXPERIMENTS.md) document earlier local findings worth retesting when instrumentation changes.
