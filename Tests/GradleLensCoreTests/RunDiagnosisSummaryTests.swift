import Foundation
import Testing
@testable import GradleLensCore

@Suite("Run diagnosis summary")
struct RunDiagnosisSummaryTests {
    private let baseDate = Date(timeIntervalSince1970: 1_760_000_000)

    private func makeDetail(
        id: UUID = UUID(),
        offsetSeconds: TimeInterval = 0,
        duration: TimeInterval = 10,
        outcome: BuildOutcome = .succeeded,
        basis: TimingBasis = .client,
        source: ReportSource? = .launcher,
        partial: Bool = false,
        failedTasks: [String] = [],
        failure: String? = nil,
        scriptFailed: Bool? = nil,
        exitCode: Int? = nil,
        tasks: [ProfileTask] = [],
        tests: [TestAttemptRecord]? = nil,
        includeReport: Bool = true,
        coverage: EvidenceCoverage? = nil
    ) -> BuildDetail {
        let startedAt = baseDate.addingTimeInterval(offsetSeconds)
        var context = RunContext(basis: basis)
        context.schema = source == .launcher ? ReportContract.clientSchemaVersion
            : source == .automatic ? ReportContract.workSchemaVersion
            : source == .legacyScan ? ReportContract.legacySchemaVersion
            : nil
        context.source = source
        context.partial = partial
        context.failedTasks = failedTasks
        context.failure = failure
        context.scriptFailed = scriptFailed
        context.exitCode = exitCode
        context.jdk = "21.0.10"
        context.coverage = coverage
        let record = BuildRecord(
            id: id,
            projectID: "demo",
            startedAt: startedAt,
            duration: duration,
            outcome: outcome,
            requestedTasks: ["check"],
            gradleVersion: "9.8.2",
            gitBranch: "main",
            context: context
        )
        guard includeReport else {
            return BuildDetail(record: record, report: nil)
        }
        let summary = ProfileSummary(
            totalBuildTime: duration,
            startup: 0,
            settingsAndBuildSrc: 0,
            loadingProjects: 0,
            configuringProjects: 0,
            artifactTransforms: 0,
            taskExecution: duration
        )
        let report = ProfileReport(
            sourcePath: "/projects/demo/run-\(id.uuidString).json",
            startedAt: startedAt,
            requestedTasks: ["check"],
            summary: summary,
            configuration: [],
            dependencyResolution: [],
            artifactTransforms: [],
            projectTotals: [],
            tasks: tasks,
            declaredOutcome: outcome,
            testExecutions: tests
        )
        return BuildDetail(record: record, report: report)
    }

    @Test func slowSerializedRegressionLeadsWithSignedMagnitudeAndCompareNextCheck() {
        let baseline = makeDetail(
            offsetSeconds: 0,
            duration: 5.0,
            tasks: [
                ProfileTask(path: ":app:compile", duration: 3.0, result: .executed, startOffset: 0.5),
                ProfileTask(path: ":lib:compile", duration: 3.0, result: .executed, startOffset: 0.5)
            ]
        )
        let candidate = makeDetail(
            offsetSeconds: 60,
            duration: 8.0,
            tasks: [
                ProfileTask(path: ":app:compile", duration: 3.0, result: .executed, startOffset: 0.5),
                ProfileTask(path: ":lib:compile", duration: 3.0, result: .executed, startOffset: 3.5)
            ]
        )
        let comparison = BuildComparator().compare(baseline: baseline, candidate: candidate)
        let summary = RunDiagnosisSummary.build(detail: candidate, comparison: comparison)

        #expect(summary.severity == .regression)
        #expect(summary.headline.contains("tasks ran with less overlap"))
        #expect(summary.magnitudeOrFailure.contains(DurationFormat.signed(3.0)))
        #expect(summary.magnitudeOrFailure.contains("+60%"))
        #expect(!summary.evidenceLimits.isEmpty)
        #expect(summary.nextCheckAction == .comparePrevious)
    }

    @Test func slowLostReuseRegressionReportsReuseCause() {
        let baseline = makeDetail(
            offsetSeconds: 0,
            duration: 2.0,
            tasks: [
                ProfileTask(path: ":app:compile", duration: 0.1, result: .fromCache, startOffset: 0.2)
            ]
        )
        let candidate = makeDetail(
            offsetSeconds: 60,
            duration: 5.0,
            tasks: [
                ProfileTask(
                    path: ":app:compile",
                    duration: 3.1,
                    result: .executed,
                    startOffset: 0.2,
                    reasons: ["Input changed"]
                )
            ]
        )
        let comparison = BuildComparator().compare(baseline: baseline, candidate: candidate)
        let summary = RunDiagnosisSummary.build(detail: candidate, comparison: comparison)

        #expect(summary.severity == .regression)
        #expect(summary.headline.contains("reran") || summary.headline.contains("reuse"))
        #expect(summary.magnitudeOrFailure.contains(DurationFormat.signed(3.0)))
        #expect(summary.magnitudeOrFailure.contains("+150%"))
        #expect(summary.nextCheckAction == .comparePrevious)
    }

    @Test func failedTestsPreserveDistinctSuitesAndAmbiguousRepeatFailures() {
        let tests = [
            TestAttemptRecord(
                taskPath: ":distinctSuitesTest",
                suiteName: "shop.CheckoutTest",
                className: "shop.CheckoutTest",
                testName: "calculatesTax",
                attempt: 1,
                outcome: .failed,
                duration: 0.25,
                failureCount: 1,
                retryEvidence: .ambiguous
            ),
            TestAttemptRecord(
                taskPath: ":distinctSuitesTest",
                suiteName: "shop.CheckoutTest",
                className: "shop.CheckoutTest",
                testName: "calculatesTax",
                attempt: 2,
                outcome: .passed,
                duration: 0.20,
                retryEvidence: .ambiguous
            ),
            TestAttemptRecord(
                taskPath: ":distinctSuitesTest",
                suiteName: "orders.CheckoutTest",
                className: "orders.CheckoutTest",
                testName: "calculatesTax",
                attempt: 1,
                outcome: .failed,
                duration: 0.30,
                failureCount: 1
            )
        ]
        let detail = makeDetail(
            outcome: .failed,
            failedTasks: [":distinctSuitesTest"],
            tasks: [ProfileTask(path: ":distinctSuitesTest", duration: 1.0, result: .failed, startOffset: 0.1)],
            tests: tests
        )
        let summary = RunDiagnosisSummary.build(detail: detail, comparison: nil)

        #expect(summary.severity == .failure)
        #expect(summary.headline.contains("2 tests failed"))
        #expect(summary.headline.contains(":distinctSuitesTest"))
        #expect(summary.magnitudeOrFailure.contains("shop.CheckoutTest"))
        #expect(summary.magnitudeOrFailure.contains("orders.CheckoutTest"))
        #expect(summary.magnitudeOrFailure.contains("ambiguous repeat"))
        #expect(summary.evidenceLimits.contains { $0.contains("ambiguous repeated attempts") })
        #expect(summary.nextCheckAction == .inspectFailedTests)
    }

    @Test func failedTaskWithoutTestEventsTargetsFailingTask() {
        let detail = makeDetail(
            outcome: .failed,
            failedTasks: [":app:compileKotlin"],
            tasks: [ProfileTask(path: ":app:compileKotlin", duration: 1.5, result: .failed, startOffset: 0.2)]
        )
        let summary = RunDiagnosisSummary.build(detail: detail, comparison: nil)

        #expect(summary.severity == .failure)
        #expect(summary.headline == "Task :app:compileKotlin failed")
        #expect(summary.magnitudeOrFailure.contains(":app:compileKotlin"))
        #expect(summary.nextCheckAction == .inspectFailedTask(":app:compileKotlin"))
    }

    @Test func scriptFailureWithoutFailingTaskPromptsLogInspection() {
        let detail = makeDetail(
            outcome: .failed,
            failure: "GradleScriptException",
            scriptFailed: true,
            exitCode: 1
        )
        let summary = RunDiagnosisSummary.build(detail: detail, comparison: nil)

        #expect(summary.severity == .failure)
        #expect(summary.headline == "Build script failed")
        #expect(summary.magnitudeOrFailure.contains("GradleScriptException"))
        #expect(summary.magnitudeOrFailure.contains("exit code 1"))
        #expect(summary.nextCheckAction == .inspectLogOrJUnit)
    }

    @Test func missingPartialAndUnknownRunsNeverReportAllClear() {
        let missingReport = makeDetail(
            outcome: .succeeded,
            basis: .client,
            source: .launcher,
            includeReport: false
        )
        let missingSummary = RunDiagnosisSummary.build(detail: missingReport, comparison: nil)
        #expect(missingSummary.severity == .missingEvidence)
        #expect(missingSummary.headline.contains("Missing task evidence"))
        #expect(missingSummary.evidenceLimits.contains { $0.contains("summary metadata remains") })
        #expect(missingSummary.nextCheckAction == .inspectLogOrJUnit)

        let partialRun = makeDetail(
            outcome: .succeeded,
            basis: .span,
            source: .automatic,
            partial: true,
            tasks: [ProfileTask(path: ":app:check", duration: 1.0, result: .executed, startOffset: 0)]
        )
        let partialSummary = RunDiagnosisSummary.build(detail: partialRun, comparison: nil)
        #expect(partialSummary.severity == .missingEvidence)
        #expect(partialSummary.evidenceLimits.contains { $0.contains("Incomplete or conflicting") })
        #expect(partialSummary.evidenceLimits.contains { $0.contains("Automatic task-only timing") })
        #expect(partialSummary.nextCheckAction == .inspectLogOrJUnit)

        let unknownLegacy = makeDetail(
            outcome: .unknown,
            basis: .legacy,
            source: .legacyScan,
            tasks: []
        )
        let unknownSummary = RunDiagnosisSummary.build(detail: unknownLegacy, comparison: nil)
        #expect(unknownSummary.severity == .missingEvidence)
        #expect(unknownSummary.evidenceLimits.contains { $0.contains("No reliable final result") })
        #expect(unknownSummary.evidenceLimits.contains { $0.contains("Legacy capture") })
        #expect(unknownSummary.nextCheckAction == .openCaptureRun)
    }

    @Test func automaticSpanRunStaysEligibleWithExplicitClientTimeLimit() {
        let baseline = makeDetail(
            offsetSeconds: 0,
            duration: 2.0,
            basis: .span,
            source: .automatic,
            tasks: [ProfileTask(path: ":app:check", duration: 2.0, result: .executed, startOffset: 0)]
        )
        let current = makeDetail(
            offsetSeconds: 60,
            duration: 2.1,
            basis: .span,
            source: .automatic,
            tasks: [ProfileTask(path: ":app:check", duration: 2.1, result: .executed, startOffset: 0)]
        )
        let comparison = BuildComparator().compare(baseline: baseline, candidate: current)
        let summary = RunDiagnosisSummary.build(detail: current, comparison: comparison)

        #expect(summary.severity == .steady)
        #expect(summary.evidenceLimits.contains { $0.contains("Automatic task-only timing") })
        #expect(summary.nextCheckAction == .showTrends)
    }

    @Test func sustainedSlowInsightProducesRegressionWithLimits() throws {
        let history = (0..<6).map { index in
            makeDetail(
                offsetSeconds: Double(index) * 1_000,
                duration: 10.0,
                tasks: [ProfileTask(path: ":app:check", duration: 8.0, result: .executed, startOffset: 1.0)]
            )
        }
        let current = makeDetail(
            offsetSeconds: 10_000,
            duration: 14.0,
            tasks: [ProfileTask(path: ":app:check", duration: 12.0, result: .executed, startOffset: 1.0)]
        )
        let detailsByID = Dictionary(uniqueKeysWithValues: history.map { ($0.record.id, $0) })
        let insight = try #require(
            BuildInsights.analyze(current, history: history.map(\.record)) { detailsByID[$0.id]! }
        )
        let comparison = BuildComparator().compare(baseline: history.last!, candidate: current)
        let summary = RunDiagnosisSummary.build(detail: current, comparison: comparison, insight: insight)

        #expect(summary.severity == .regression)
        #expect(summary.magnitudeOrFailure.contains(DurationFormat.signed(4.0)))
        #expect(summary.magnitudeOrFailure.contains("+40%"))
        #expect(summary.nextCheckAction == .compareTypical)
    }

    @Test func sustainedRegressionUsesTheSameBaselineForCauseAndAction() throws {
        func run(_ index: Int, compile: Double, lint: Double) -> BuildDetail {
            makeDetail(offsetSeconds: Double(index) * 60, duration: compile + lint + 2, tasks: [
                ProfileTask(path: ":compile", duration: compile, result: .executed, startOffset: 1),
                ProfileTask(path: ":lint", duration: lint, result: .executed, startOffset: 1 + compile),
            ])
        }
        let typical = (0..<7).map { run($0, compile: 4, lint: 2) }
        let previous = run(8, compile: 8, lint: 1.55)
        let history = typical + [run(7, compile: 8, lint: 2), previous]
        let current = run(9, compile: 8, lint: 2)
        let byID = Dictionary(uniqueKeysWithValues: history.map { ($0.record.id, $0) })
        let insight = try #require(BuildInsights.analyze(current, history: history.map(\.record)) { byID[$0.id]! })
        let comparison = BuildComparator().compare(baseline: previous, candidate: current)
        let summary = RunDiagnosisSummary.build(detail: current, comparison: comparison, insight: insight)
        #expect(insight.sustained)
        #expect(insight.representative?.duration == 8)
        #expect(summary.magnitudeOrFailure.contains(DurationFormat.signed(4)))
        #expect(summary.headline.contains(":compile"))
        #expect(!summary.headline.contains(":lint"))
        #expect(summary.nextCheckAction == .compareTypical)
        #expect(summary == RunDiagnosisSummary.build(detail: current, comparison: nil, insight: insight))
        let unrelated = RunDiagnosisSummary.build(detail: typical[0], comparison: comparison, insight: insight)
        #expect(unrelated.severity != .regression)
    }
}
