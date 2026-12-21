import Foundation
import Testing
@testable import GradleLensCore

@Suite("Elapsed time accounting")
struct ElapsedAccountingTests {
    private func makeDetail(
        basis: TimingBasis,
        duration: TimeInterval,
        tasks: [ProfileTask]
    ) -> BuildDetail {
        var context = RunContext(basis: basis)
        context.source = basis == .client ? .launcher : .automatic
        let record = BuildRecord(
            projectID: "proj-1",
            startedAt: Date(timeIntervalSince1970: 1_787_000_000),
            duration: duration,
            outcome: .succeeded,
            requestedTasks: [":work"],
            gradleVersion: "9.8.2",
            context: context
        )
        let summary = ProfileSummary(
            totalBuildTime: duration,
            startup: 0,
            settingsAndBuildSrc: 0,
            loadingProjects: 0,
            configuringProjects: 0,
            artifactTransforms: 0,
            taskExecution: 0
        )
        let report = ProfileReport(
            sourcePath: "scan-test.json",
            startedAt: record.startedAt,
            requestedTasks: record.requestedTasks,
            summary: summary,
            configuration: [],
            dependencyResolution: [],
            artifactTransforms: [],
            projectTotals: [],
            tasks: tasks
        )
        return BuildDetail(record: record, report: report)
    }

    @Test("Client run reconciles wall-clock intervals and keeps cumulative parallel work separate")
    func clientRunReconcilesAndSeparatesParallelWork() throws {
        let tasks = [
            ProfileTask(path: ":a", duration: 0.8, result: .executed, startOffset: 0.8),
            ProfileTask(path: ":b", duration: 0.9, result: .executed, startOffset: 0.9),
        ]
        let detail = makeDetail(basis: .client, duration: 2.0, tasks: tasks)
        let boundaries = LifecycleBoundaries(
            settingsDuration: 0.1,
            projectEvaluationDuration: 0.5,
            settingsStartOffset: 0.05,
            projectEvaluationStartOffset: 0.15
        )
        let accounting = try #require(ElapsedAccounting.analyze(detail: detail, boundaries: boundaries))

        #expect(accounting.basis == .client)
        #expect(accounting.clientElapsed == 2.0)
        #expect(abs((accounting.taskSpan ?? -1) - 1.0) <= ElapsedAccounting.reconciliationTolerance)
        #expect(abs((accounting.activeTaskTime ?? -1) - 1.0) <= ElapsedAccounting.reconciliationTolerance)
        #expect(abs((accounting.taskGaps ?? -1) - 0.0) <= ElapsedAccounting.reconciliationTolerance)
        #expect(abs(accounting.cumulativeTaskWork - 1.7) <= ElapsedAccounting.reconciliationTolerance)
        #expect(abs((accounting.parallelOverlapSaved ?? -1) - 0.7) <= ElapsedAccounting.reconciliationTolerance)
        #expect(abs((accounting.beforeFirstTask ?? -1) - 0.8) <= ElapsedAccounting.reconciliationTolerance)
        #expect(abs((accounting.afterLastTask ?? -1) - 0.2) <= ElapsedAccounting.reconciliationTolerance)
        #expect(accounting.missingClientBoundsNote == nil)
        #expect(accounting.missingBoundariesNote == nil)

        #expect(abs(accounting.wallClockTotal - 2.0) <= ElapsedAccounting.reconciliationTolerance)
        #expect(abs(accounting.unexplainedTotal - 0.4) <= ElapsedAccounting.reconciliationTolerance)

        let unexplainedPre = try #require(accounting.intervals.first { $0.kind == .unexplainedBeforeTasks })
        #expect(!unexplainedPre.isExplained)
        #expect(unexplainedPre.label == "Unexplained before first task (startup, daemon, task graph or unmeasured configuration)")
        #expect(abs(unexplainedPre.duration - 0.2) <= ElapsedAccounting.reconciliationTolerance)

        let after = try #require(accounting.intervals.first { $0.kind == .afterLastTask })
        #expect(!after.isExplained)
        #expect(after.label == "After last task (unexplained post-task / client shutdown)")
        #expect(abs(after.duration - 0.2) <= ElapsedAccounting.reconciliationTolerance)

        let settings = try #require(accounting.intervals.first { $0.kind == .settingsEvaluation })
        #expect(settings.isExplained)
        #expect(abs(settings.duration - 0.1) <= ElapsedAccounting.reconciliationTolerance)

        let projects = try #require(accounting.intervals.first { $0.kind == .projectEvaluation })
        #expect(projects.isExplained)
        #expect(abs(projects.duration - 0.5) <= ElapsedAccounting.reconciliationTolerance)
    }

    @Test("Pre-task delay increases pre-task and project evaluation without inflating task work")
    func preTaskDelayStaysOutsideTaskWork() throws {
        let control = try #require(ElapsedAccounting.analyze(
            detail: makeDetail(
                basis: .client,
                duration: 1.0,
                tasks: [ProfileTask(path: ":work", duration: 0.05, result: .executed, startOffset: 0.30)]
            ),
            boundaries: LifecycleBoundaries(settingsDuration: 0.05, projectEvaluationDuration: 0.10)
        ))
        let delayed = try #require(ElapsedAccounting.analyze(
            detail: makeDetail(
                basis: .client,
                duration: 1.6,
                tasks: [ProfileTask(path: ":work", duration: 0.05, result: .executed, startOffset: 0.90)]
            ),
            boundaries: LifecycleBoundaries(settingsDuration: 0.05, projectEvaluationDuration: 0.70)
        ))

        #expect(abs((delayed.beforeFirstTask ?? 0) - (control.beforeFirstTask ?? 0) - 0.6) <= ElapsedAccounting.reconciliationTolerance)
        let controlProj = try #require(control.intervals.first { $0.kind == .projectEvaluation }?.duration)
        let delayedProj = try #require(delayed.intervals.first { $0.kind == .projectEvaluation }?.duration)
        #expect(abs((delayedProj - controlProj) - 0.6) <= ElapsedAccounting.reconciliationTolerance)
        #expect(abs((delayed.taskSpan ?? 0) - (control.taskSpan ?? 0)) <= ElapsedAccounting.reconciliationTolerance)
        #expect(abs(delayed.cumulativeTaskWork - control.cumulativeTaskWork) <= ElapsedAccounting.reconciliationTolerance)
    }

    @Test("Missing lifecycle boundaries label all pre-task time as unexplained")
    func missingBoundariesLabelsPreTaskUnexplained() throws {
        let detail = makeDetail(
            basis: .client,
            duration: 1.2,
            tasks: [ProfileTask(path: ":work", duration: 0.4, result: .executed, startOffset: 0.7)]
        )
        let accounting = try #require(ElapsedAccounting.analyze(detail: detail, boundaries: nil))

        #expect(accounting.missingBoundariesNote != nil)
        #expect(accounting.intervals.first { $0.kind == .settingsEvaluation } == nil)
        #expect(accounting.intervals.first { $0.kind == .projectEvaluation } == nil)
        let unexplainedPre = try #require(accounting.intervals.first { $0.kind == .unexplainedBeforeTasks })
        #expect(!unexplainedPre.isExplained)
        #expect(abs(unexplainedPre.duration - 0.7) <= ElapsedAccounting.reconciliationTolerance)
        #expect(abs(accounting.wallClockTotal - 1.2) <= ElapsedAccounting.reconciliationTolerance)
    }

    @Test("Nested lifecycle boundaries are clamped without double counting")
    func nestedBoundariesClampedWithoutDoubleCounting() throws {
        let detail = makeDetail(
            basis: .client,
            duration: 1.0,
            tasks: [ProfileTask(path: ":work", duration: 0.4, result: .executed, startOffset: 0.5)]
        )
        let boundaries = LifecycleBoundaries(
            settingsDuration: 0.3,
            projectEvaluationDuration: 0.4,
            settingsStartOffset: 0.0,
            projectEvaluationStartOffset: 0.1
        )
        let accounting = try #require(ElapsedAccounting.analyze(detail: detail, boundaries: boundaries))

        let settings = try #require(accounting.intervals.first { $0.kind == .settingsEvaluation })
        let projects = try #require(accounting.intervals.first { $0.kind == .projectEvaluation })
        #expect(abs(settings.duration - 0.3) <= ElapsedAccounting.reconciliationTolerance)
        #expect(abs(projects.duration - 0.2) <= ElapsedAccounting.reconciliationTolerance)
        #expect(abs(accounting.wallClockTotal - 1.0) <= ElapsedAccounting.reconciliationTolerance)
    }

    @Test("Automatic span run sets client bounds nil and accounts active task time plus gaps")
    func spanRunOmitsClientBoundsAndAccountsTaskSpan() throws {
        let tasks = [
            ProfileTask(path: ":a", duration: 0.2, result: .executed, startOffset: 0.0),
            ProfileTask(path: ":b", duration: 0.3, result: .executed, startOffset: 0.5),
        ]
        let detail = makeDetail(basis: .span, duration: 0.8, tasks: tasks)
        let accounting = try #require(ElapsedAccounting.analyze(detail: detail))

        #expect(accounting.clientElapsed == nil)
        #expect(accounting.beforeFirstTask == nil)
        #expect(accounting.afterLastTask == nil)
        #expect(accounting.missingClientBoundsNote != nil)
        #expect(abs((accounting.taskSpan ?? -1) - 0.8) <= ElapsedAccounting.reconciliationTolerance)
        #expect(abs((accounting.activeTaskTime ?? -1) - 0.5) <= ElapsedAccounting.reconciliationTolerance)
        #expect(abs((accounting.taskGaps ?? -1) - 0.3) <= ElapsedAccounting.reconciliationTolerance)
        #expect(abs(accounting.wallClockTotal - 0.8) <= ElapsedAccounting.reconciliationTolerance)
        #expect(abs(accounting.unexplainedTotal - 0.3) <= ElapsedAccounting.reconciliationTolerance)
    }

    @Test("Zero-task client run reconciles and unsupported bases return nil")
    func zeroTaskClientAndUnsupportedBases() throws {
        let zeroTask = makeDetail(basis: .client, duration: 0.6, tasks: [])
        let accounting = try #require(ElapsedAccounting.analyze(
            detail: zeroTask,
            boundaries: LifecycleBoundaries(settingsDuration: 0.1, projectEvaluationDuration: nil, coverage: .partial)
        ))
        #expect(accounting.taskSpan == nil)
        #expect(accounting.cumulativeTaskWork == 0)
        #expect(accounting.missingBoundariesNote != nil)
        #expect(abs(accounting.wallClockTotal - 0.6) <= ElapsedAccounting.reconciliationTolerance)
        #expect(abs(accounting.unexplainedTotal - 0.5) <= ElapsedAccounting.reconciliationTolerance)

        for unsupported in [TimingBasis.unavailable, .legacy, .profile] {
            let detail = makeDetail(basis: unsupported, duration: 1.0, tasks: [])
            #expect(ElapsedAccounting.analyze(detail: detail) == nil)
        }
    }

    @Test("Sub-millisecond residuals remain in wall-clock total to preserve reconciliation")
    func subMillisecondResidualPreservesReconciliation() throws {
        let detail = makeDetail(
            basis: .client,
            duration: 0.7007,
            tasks: [ProfileTask(path: ":work", duration: 0.2, result: .executed, startOffset: 0.5004)]
        )
        let boundaries = LifecycleBoundaries(settingsDuration: 0.1, projectEvaluationDuration: 0.4)
        let accounting = try #require(ElapsedAccounting.analyze(detail: detail, boundaries: boundaries))

        #expect(abs(accounting.wallClockTotal - 0.7007) <= ElapsedAccounting.reconciliationTolerance)
        let unexplainedPre = try #require(accounting.intervals.first { $0.kind == .unexplainedBeforeTasks })
        #expect(!unexplainedPre.isExplained)
        let after = try #require(accounting.intervals.first { $0.kind == .afterLastTask })
        #expect(!after.isExplained)
    }

    @Test("Real Gradle 9 lab confirms injected pre-task delay stays outside task work")
    func realGradleElapsedAccountingLab() async throws {
        guard let labPath = ProcessInfo.processInfo.environment["GRADLELENS_ELAPSED_LAB"], !labPath.isEmpty else {
            return
        }
        let labURL = URL(fileURLWithPath: labPath)
        let decoder = JSONDecoder()
        let indexer = BuildIndexer()

        func loadScenario(_ name: String) async throws -> ElapsedAccounting {
            let projDir = labURL.appendingPathComponent("scenarios/\(name)")
            let store = try BuildHistoryStore.inMemory()
            let project = GradleProject(rootPath: projDir.path, name: name, lastOpenedAt: .now, source: .manual)
            try await store.upsertProject(project)
            let (result, _) = try await indexer.index(project: project, store: store)
            #expect(result.issues.isEmpty, "Unexpected index issues for \(name): \(result.issues.joined(separator: "; "))")
            let builds = try await store.builds(forProjectID: project.id)
            let record = try #require(builds.first)
            let detail = try await store.detail(for: record)
            let boundariesURL = projDir.appendingPathComponent("boundaries.json")
            let boundaries = try decoder.decode(LifecycleBoundaries.self, from: Data(contentsOf: boundariesURL))
            return try #require(ElapsedAccounting.analyze(detail: detail, boundaries: boundaries))
        }

        let control = try await loadScenario("control")
        let delayed = try await loadScenario("delayed")

        #expect(control.basis == .client)
        #expect(delayed.basis == .client)
        let controlClient = try #require(control.clientElapsed)
        let delayedClient = try #require(delayed.clientElapsed)
        #expect(abs(control.wallClockTotal - controlClient) <= ElapsedAccounting.reconciliationTolerance)
        #expect(abs(delayed.wallClockTotal - delayedClient) <= ElapsedAccounting.reconciliationTolerance)

        let controlProj = try #require(control.intervals.first { $0.kind == .projectEvaluation }?.duration)
        let delayedProj = try #require(delayed.intervals.first { $0.kind == .projectEvaluation }?.duration)
        #expect(delayedProj - controlProj >= 0.45, "Expected ~600ms delay in projectEvaluation, got \((delayedProj - controlProj) * 1000)ms")

        let controlBefore = try #require(control.beforeFirstTask)
        let delayedBefore = try #require(delayed.beforeFirstTask)
        #expect(delayedBefore - controlBefore >= 0.45, "Expected ~600ms delay in beforeFirstTask, got \((delayedBefore - controlBefore) * 1000)ms")

        let controlSpan = try #require(control.taskSpan)
        let delayedSpan = try #require(delayed.taskSpan)
        #expect(abs(delayedSpan - controlSpan) < 0.20, "Task span shifted unexpectedly: control=\(controlSpan)s delayed=\(delayedSpan)s")
        #expect(abs(delayed.cumulativeTaskWork - control.cumulativeTaskWork) < 0.20, "Cumulative task work shifted unexpectedly: control=\(control.cumulativeTaskWork)s delayed=\(delayed.cumulativeTaskWork)s")

        for interval in control.intervals + delayed.intervals where interval.kind == .unexplainedBeforeTasks || interval.kind == .afterLastTask {
            #expect(!interval.isExplained)
        }
    }
}
