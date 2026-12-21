import Foundation
import Testing

@testable import GradleLensCore

@Suite("Cache trends")
struct CacheTrendsTests {
    @Test("Computes reuse separately and keeps hit rate unavailable when misses are unobserved")
    func reuseWithoutObservedMisses() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)

        let run1 = makeDetail(
            at: start,
            duration: 10,
            tasks: [
                ProfileTask(path: ":a", duration: 4, result: .executed),
                ProfileTask(path: ":b", duration: 1, result: .fromCache),
                ProfileTask(path: ":c", duration: 0.5, result: .upToDate),
                ProfileTask(path: ":d", duration: 0, result: .skipped),
            ]
        )
        let run2 = makeDetail(
            at: start.addingTimeInterval(60),
            duration: 8,
            tasks: [
                ProfileTask(path: ":a", duration: 5, result: .executed),
                ProfileTask(path: ":b", duration: 2, result: .executed),
                ProfileTask(path: ":c", duration: 0.2, result: .upToDate),
                ProfileTask(path: ":d", duration: 0.1, result: .fromCache),
            ]
        )
        // Missing report and unknown task outcome must still count in totalRuns (denominator of coverage).
        let runMissingReport = BuildDetail(
            record: BuildRecord(
                projectID: "/tmp/cache-trends",
                startedAt: start.addingTimeInterval(120),
                duration: 9,
                outcome: .succeeded,
                requestedTasks: ["build"]
            ),
            report: nil
        )
        let runUnknownTask = makeDetail(
            at: start.addingTimeInterval(180),
            duration: 9,
            tasks: [
                ProfileTask(path: ":a", duration: 3, result: .executed),
                ProfileTask(path: ":x", duration: 1, result: .unknown),
            ]
        )

        let summary = CacheTrendAnalyzer.analyze(details: [run1, run2, runMissingReport, runUnknownTask])

        #expect(summary.totalRuns == 4)
        #expect(summary.reuseSampleCount == 2)
        #expect(abs(summary.reuseCoverage - 0.5) < 1e-9)

        let reuse = try #require(summary.reuseRatePercent)
        let expectedRun1 = (2.0 / 3.0) * 100.0
        let expectedRun2 = (2.0 / 4.0) * 100.0
        let expectedMedian = (expectedRun1 + expectedRun2) / 2.0
        #expect(reuse.count == 2)
        #expect(abs(reuse.p50 - expectedMedian) < 1e-9)
        #expect(reuse.p90 >= reuse.p50 && reuse.p99 >= reuse.p90)

        #expect(summary.hitRatePercent == nil)
        #expect(summary.observedHitCount == 0)
        #expect(summary.observedMissCount == 0)
        #expect(summary.hitRateSampleCount == 0)
        #expect(summary.hitRateCoverage == 0)
        let reason = try #require(summary.hitRateUnavailableReason)
        #expect(reason.localizedCaseInsensitiveContains("miss"))
        #expect(reason.localizedCaseInsensitiveContains("not counted"))
    }

    @Test("Computes hit rate strictly from observed hits and misses with separate coverage")
    func explicitObservedHitsAndMisses() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)

        let observations = [
            CacheTrendObservation(
                runID: UUID(),
                startedAt: start,
                upToDateTasks: 5,
                fromCacheTasks: 3,
                executedTasks: 2,
                observedCacheHits: 3,
                observedCacheMisses: 1
            ),
            CacheTrendObservation(
                runID: UUID(),
                startedAt: start.addingTimeInterval(60),
                upToDateTasks: 0,
                fromCacheTasks: 1,
                executedTasks: 9,
                observedCacheHits: 1,
                observedCacheMisses: 3
            ),
            // Unobserved misses: contributes to reuse, NOT to hit rate.
            CacheTrendObservation(
                runID: UUID(),
                startedAt: start.addingTimeInterval(120),
                upToDateTasks: 4,
                fromCacheTasks: 2,
                executedTasks: 4,
                observedCacheHits: 2,
                observedCacheMisses: nil
            ),
            // Zero lookups observed: contributes to reuse, NOT to hit rate.
            CacheTrendObservation(
                runID: UUID(),
                startedAt: start.addingTimeInterval(180),
                upToDateTasks: 10,
                fromCacheTasks: 0,
                executedTasks: 0,
                observedCacheHits: 0,
                observedCacheMisses: 0
            ),
        ]

        let summary = CacheTrendAnalyzer.analyze(observations: observations)

        #expect(summary.totalRuns == 4)
        #expect(summary.reuseSampleCount == 4)
        #expect(abs(summary.reuseCoverage - 1.0) < 1e-9)

        #expect(summary.hitRateSampleCount == 2)
        #expect(abs(summary.hitRateCoverage - 0.5) < 1e-9)
        #expect(summary.observedHitCount == 4)
        #expect(summary.observedMissCount == 4)
        #expect(summary.hitRateUnavailableReason == nil)

        let hitRate = try #require(summary.hitRatePercent)
        #expect(hitRate.count == 2)
        #expect(abs(hitRate.p50 - 50.0) < 1e-9) // median of [25%, 75%]

        let reuse = try #require(summary.reuseRatePercent)
        // Reuse rates: 80%, 10%, 60%, 100% -> sorted [10, 60, 80, 100] -> median 70%
        #expect(abs(reuse.p50 - 70.0) < 1e-9)
    }

    @Test("Handles zero observed cache lookups without dividing by zero")
    func zeroLookupsOnly() throws {
        let obs = CacheTrendObservation(
            runID: UUID(),
            startedAt: Date(timeIntervalSince1970: 1_800_000_000),
            upToDateTasks: 3,
            fromCacheTasks: 0,
            executedTasks: 0,
            observedCacheHits: 0,
            observedCacheMisses: 0
        )

        let summary = CacheTrendAnalyzer.analyze(observations: [obs])
        #expect(summary.reuseRatePercent?.p50 == 100.0)
        #expect(summary.hitRatePercent == nil)
        #expect(summary.hitRateSampleCount == 0)
        #expect(summary.hitRateUnavailableReason != nil)
    }

    @Test("Estimates work saving only with comparable execution baseline and labels uncertainty")
    func estimatedWorkSaving() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)

        // Five executed runs for :compile establish median = 5.0s (sorted: 4, 5, 5, 5, 6).
        let executedDurations = [4.0, 5.0, 6.0, 5.0, 5.0]
        var details = executedDurations.enumerated().map { index, duration in
            makeDetail(
                at: start.addingTimeInterval(Double(index) * 60),
                duration: 10,
                tasks: [ProfileTask(path: ":compile", duration: duration, result: .executed)]
            )
        }
        // Two restored runs: :compile saves 4.0s and 4.5s; :neverExecuted has no baseline and is excluded.
        details.append(makeDetail(
            at: start.addingTimeInterval(400),
            duration: 3,
            tasks: [
                ProfileTask(path: ":compile", duration: 1.0, result: .fromCache),
                ProfileTask(path: ":neverExecuted", duration: 0.4, result: .fromCache),
            ]
        ))
        details.append(makeDetail(
            at: start.addingTimeInterval(500),
            duration: 3,
            tasks: [
                ProfileTask(path: ":compile", duration: 0.5, result: .fromCache),
                ProfileTask(path: ":neverExecuted", duration: 0.2, result: .fromCache),
            ]
        ))

        let summary = CacheTrendAnalyzer.analyze(details: details)
        let saving = try #require(summary.estimatedWorkSaving)
        #expect(abs(saving.totalWorkSaved - 8.5) < 1e-9)
        #expect(abs(saving.perRunMedianWorkSaved - 4.25) < 1e-9)
        #expect(saving.comparableTaskCount == 1)
        #expect(saving.unmatchedRestoredTaskCount == 1)
        #expect(saving.uncertaintyLabel.localizedCaseInsensitiveContains("estimate"))
        #expect(saving.uncertaintyLabel.localizedCaseInsensitiveContains("parallel"))
        #expect(saving.uncertaintyLabel.localizedCaseInsensitiveContains("elapsed"))
        #expect(saving.uncertaintyLabel.localizedCaseInsensitiveContains("excluded"))
        #expect(!saving.uncertaintyLabel.localizedCaseInsensitiveContains("low-sample"))

        // Low-sample warning when baseline has < 5 executed observations.
        let lowSampleDetails = [
            makeDetail(at: start, duration: 6, tasks: [ProfileTask(path: ":compile", duration: 4.0, result: .executed)]),
            makeDetail(at: start.addingTimeInterval(60), duration: 7, tasks: [ProfileTask(path: ":compile", duration: 6.0, result: .executed)]),
            makeDetail(at: start.addingTimeInterval(120), duration: 2, tasks: [ProfileTask(path: ":compile", duration: 1.0, result: .fromCache)]),
        ]
        let lowSampleSaving = try #require(CacheTrendAnalyzer.analyze(details: lowSampleDetails).estimatedWorkSaving)
        #expect(abs(lowSampleSaving.totalWorkSaved - 4.0) < 1e-9)
        #expect(lowSampleSaving.uncertaintyLabel.localizedCaseInsensitiveContains("low-sample"))

        // Returns nil when no fromCache task has an executed baseline.
        let noBaselineDetails = [
            makeDetail(at: start, duration: 2, tasks: [ProfileTask(path: ":onlyCached", duration: 0.8, result: .fromCache)]),
            makeDetail(at: start.addingTimeInterval(60), duration: 2, tasks: [ProfileTask(path: ":onlyCached", duration: 0.7, result: .fromCache)]),
        ]
        #expect(CacheTrendAnalyzer.analyze(details: noBaselineDetails).estimatedWorkSaving == nil)

        // Clamps negative differences (restored slower than executed median) to zero.
        let slowerRestoreDetails = [
            makeDetail(at: start, duration: 2, tasks: [ProfileTask(path: ":fast", duration: 1.0, result: .executed)]),
            makeDetail(at: start.addingTimeInterval(60), duration: 3, tasks: [ProfileTask(path: ":fast", duration: 2.5, result: .fromCache)]),
        ]
        let clampedSaving = try #require(CacheTrendAnalyzer.analyze(details: slowerRestoreDetails).estimatedWorkSaving)
        #expect(clampedSaving.totalWorkSaved == 0)
        #expect(clampedSaving.perRunMedianWorkSaved == 0)
    }

    @Test("BuildHistoryStore.trendDashboard populates cacheTrends for matched runs and omits for profiles")
    func trendDashboardIntegration() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gradlelens-cache-trends-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try BuildHistoryStore(databaseURL: dir.appendingPathComponent("history.sqlite"))
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        try await store.upsertProject(GradleProject(
            rootPath: "/tmp/cache-trends",
            name: "cache-trends",
            lastOpenedAt: start,
            source: .manual
        ))

        let executed = makeDetail(
            at: start,
            duration: 8,
            tasks: [
                ProfileTask(path: ":core:compile", duration: 5.0, result: .executed),
                ProfileTask(path: ":app:check", duration: 1.0, result: .upToDate),
            ]
        )
        let restored = makeDetail(
            at: start.addingTimeInterval(120),
            duration: 3,
            tasks: [
                ProfileTask(path: ":core:compile", duration: 0.8, result: .fromCache),
                ProfileTask(path: ":app:check", duration: 0.5, result: .upToDate),
            ]
        )
        let profileRecord = BuildRecord(
            projectID: "/tmp/cache-trends",
            startedAt: start.addingTimeInterval(240),
            duration: 4,
            outcome: .succeeded,
            requestedTasks: ["build"],
            context: RunContext(basis: .profile)
        )
        let profileDetail = BuildDetail(
            record: profileRecord,
            report: ProfileReport(
                sourcePath: "/tmp/cache-trends/profile.html",
                startedAt: profileRecord.startedAt,
                requestedTasks: profileRecord.requestedTasks,
                summary: ProfileSummary(
                    totalBuildTime: 4, startup: 1, settingsAndBuildSrc: 0, loadingProjects: 0,
                    configuringProjects: 1, artifactTransforms: 0, taskExecution: 2
                ),
                configuration: [], dependencyResolution: [], artifactTransforms: [], projectTotals: [],
                tasks: [ProfileTask(path: ":core:compile", duration: 2.0, result: .executed)]
            )
        )

        try await store.save(executed, stamp: "test-1")
        try await store.save(restored, stamp: "test-2")
        try await store.save(profileDetail, stamp: "test-3")

        let matchedDashboard = try await store.trendDashboard(
            runs: [executed.record, restored.record],
            resolution: .day
        )
        let cacheTrends = try #require(matchedDashboard.cacheTrends)
        #expect(cacheTrends.totalRuns == 2)
        #expect(cacheTrends.reuseSampleCount == 2)
        #expect(cacheTrends.reuseCoverage == 1.0)
        #expect(cacheTrends.hitRatePercent == nil)
        #expect(cacheTrends.hitRateUnavailableReason != nil)
        let saving = try #require(cacheTrends.estimatedWorkSaving)
        #expect(abs(saving.totalWorkSaved - 4.2) < 1e-9)
        #expect(saving.comparableTaskCount == 1)

        let profileDashboard = try await store.trendDashboard(
            runs: [profileDetail.record],
            resolution: .day,
            profiles: true
        )
        #expect(profileDashboard.cacheTrends == nil)
    }

    private func makeDetail(
        at date: Date,
        duration: TimeInterval,
        tasks: [ProfileTask]
    ) -> BuildDetail {
        let record = BuildRecord(
            projectID: "/tmp/cache-trends",
            startedAt: date,
            duration: duration,
            outcome: .succeeded,
            requestedTasks: ["build"]
        )
        let report = ProfileReport(
            sourcePath: "/tmp/cache-trends/scan-\(record.id.uuidString).json",
            startedAt: date,
            requestedTasks: ["build"],
            summary: ProfileSummary(
                totalBuildTime: duration, startup: 0, settingsAndBuildSrc: 0, loadingProjects: 0,
                configuringProjects: 0, artifactTransforms: 0, taskExecution: 0, available: []
            ),
            configuration: [],
            dependencyResolution: [],
            artifactTransforms: [],
            projectTotals: [],
            tasks: tasks
        )
        return BuildDetail(record: record, report: report)
    }
}
