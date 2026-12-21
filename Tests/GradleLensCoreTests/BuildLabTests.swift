import Foundation
import Testing

@testable import GradleLensCore

@Suite("Real Gradle runs", .enabled(if: ProcessInfo.processInfo.environment["GRADLELENS_LAB"] != nil))
struct BuildLabTests {
    @Test("Concurrent clients keep separate run identities")
    func concurrent() async throws {
        let dir = try #require(ProcessInfo.processInfo.environment["GRADLELENS_LAB"])
        let root = URL(filePath: dir).deletingLastPathComponent().appendingPathComponent("Concurrent")
        let store = try BuildHistoryStore.inMemory()
        let project = try await ProjectDiscoveryService().project(at: root, source: .manual)
        try await store.upsertProject(project)
        let (result, _) = try await BuildIndexer().index(project: project, store: store)
        #expect(result.failed == 0)
        let runs = try await store.builds(forProjectID: project.id)
        #expect(Set(runs.map(\.id)).count == 2)
        #expect(runs.allSatisfy { $0.outcome == .succeeded && $0.requestedTasks == ["help"] })
    }

    @Test("Automatic capture includes composite tasks and preserves task time scope")
    func direct() async throws {
        let dir = try #require(ProcessInfo.processInfo.environment["GRADLELENS_LAB"])
        let root = URL(filePath: dir).deletingLastPathComponent().appendingPathComponent("Direct")
        let store = try BuildHistoryStore.inMemory()
        let project = try await ProjectDiscoveryService().project(at: root, source: .manual)
        try await store.upsertProject(project)
        let (result, _) = try await BuildIndexer().index(project: project, store: store)
        #expect(result.failed == 0)
        let runs = try await store.builds(forProjectID: project.id)
        try #require(runs.count == 3)
        #expect(runs[0].context.workers == 1)
        #expect(runs[0].context.flags.contains("no parallel"))
        #expect(runs[0].context.flags.contains("no build cache"))
        for run in runs.dropFirst() {
            #expect(run.context.workers == nil)
            #expect(run.context.basis == .span && run.context.exitCode == nil)
            #expect(run.context.source == .automatic)
            #expect(run.context.collectorVersion == ReportContract.collectorVersion)
            #expect(run.context.coverage?.clientTiming == .missing)
            #expect(run.context.coverage?.tasks == .observed)
            let detail = try await store.detail(for: run)
            let report = try #require(detail.report)
            #expect(report.tasks.contains { $0.path == ":tools:compileTools" })
            #expect(abs(TaskTiming(report.tasks).span - run.duration) < 0.0001)
        }
    }

    @Test("Run identities, outcomes, task reasons and snapshots survive cache reuse, clean and restart")
    func replay() async throws {
        let dir = try #require(ProcessInfo.processInfo.environment["GRADLELENS_LAB"])
        let root = URL(filePath: dir)
        let project = try await ProjectDiscoveryService().project(at: root, source: .manual)
        let evidence = try await SupportingEvidenceReader().read(root.deletingLastPathComponent().appendingPathComponent("failure.log"))
        #expect(evidence.lines.contains { $0.contains(":verifyShop FAILED") })
        let db = root.deletingLastPathComponent().appendingPathComponent("\(UUID()).sqlite")
        let store = try BuildHistoryStore(databaseURL: db)
        try await store.upsertProject(project)
        let indexer = BuildIndexer()
        let (result, _) = try await indexer.index(project: project, store: store)
        #expect(result.issues.isEmpty, "\(result.issues)")
        #expect(result.imported == 12)
        let second = try await indexer.index(project: project, store: store).0
        #expect(second.skippedExisting == 12)
        let reopened = try BuildHistoryStore(databaseURL: db)
        let runs = try await reopened.builds(forProjectID: project.id).reversed().map { $0 }
        try #require(runs.count == 12)
        #expect(Set(runs.map(\.id)).count == 12)
        let names = ["first", "reuse", "changed", "forced", "excluded", "clean", "restored",
                     "localized", "selection", "configuration", "recovered", "failure"]
        for (name, run) in zip(names, runs) {
            func stamp(_ ext: String) throws -> Date {
                let marker = root.deletingLastPathComponent().appendingPathComponent("\(name).\(ext)")
                return try #require(marker.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            }
            #expect(run.startedAt >= (try stamp("begin")).addingTimeInterval(-0.01))
            #expect(run.startedAt.addingTimeInterval(run.duration) <= (try stamp("end")).addingTimeInterval(0.01))
            let logFile = root.deletingLastPathComponent().appendingPathComponent("\(name).log")
            let log = try String(contentsOf: logFile, encoding: .utf8)
            #expect(log.contains(run.outcome == .failed ? "BUILD FAILED" : "BUILD SUCCESSFUL"))
        }
        #expect(runs.allSatisfy {
            $0.context.basis == .client && $0.duration > 0 && !$0.context.partial
                && $0.context.source == .launcher
                && $0.context.collectorVersion == ReportContract.collectorVersion
                && $0.context.coverage?.clientTiming == .observed
        })
        #expect(runs[8].context.coverage?.tasks == .empty)
        #expect(runs[9].context.coverage?.tasks == .empty)
        #expect(runs[0].context.coverage?.tasks == .observed)
        #expect(runs.filter { $0.outcome == .failed }.map(\.context.exitCode) == [1, 1, 1])
        #expect(runs.allSatisfy { $0.context.workers == 3 && $0.context.flags.contains("build cache") })
        #expect(runs[3].context.flags.contains("rerun"))
        #expect(runs[4].context.exclusions == [":catalog:render"])
        #expect(runs[8].context.failure == "TaskSelectionException")
        #expect(runs[9].context.scriptFailed == true)
        #expect(runs[9].context.failedTasks.isEmpty && runs[9].outcome == .failed)
        #expect(runs[11].context.failedTasks == [":verifyShop"])
        #expect(runs[11].previous(in: runs)?.id == runs[10].id)
        let base = try await reopened.detail(for: runs[1])
        let changed = try await reopened.detail(for: runs[2])
        let restored = try await reopened.detail(for: runs[6])
        #expect(base.report?.taskCountsByResult[.upToDate] == 2)
        #expect(restored.report?.taskCountsByResult[.fromCache] == 2)
        let tasks = try #require(changed.report?.tasks)
        #expect(tasks.filter { $0.reasons.contains("Input changed") }.count == 2)
        let timing = TaskTiming(tasks)
        #expect(timing.work > timing.busy)
        #expect(timing.span <= runs[2].duration)
        let dashboard = try await reopened.trendDashboard(runs: runs, resolution: .hour, task: ":checkout:render")
        let elapsed = try #require(dashboard.series.first { $0.metric == .elapsed })
        #expect(elapsed.summary.count == 6)
        #expect(elapsed.samples[runs[11].id] == nil)
        let durations = [0, 1, 2, 6, 7, 10].map { runs[$0].duration }.sorted()
        #expect(abs(elapsed.summary.p99 - (durations[4] * 0.05 + durations[5] * 0.95)) < 1e-8)
        let reuse = try #require(dashboard.series.first { $0.metric == .reuse })
        #expect(reuse.samples[runs[2].id] == 0)
        #expect(reuse.samples[runs[1].id] == 200.0 / 3)
        #expect(dashboard.series.first { $0.metric == .work }?.samples[runs[2].id] == timing.work)
        let diff = BuildComparator().compare(baseline: base, candidate: changed)
        #expect(diff.cacheFlips.count == 2 && diff.canCompareDuration)
        let history = try await reopened.taskHistory(":checkout:render", run: runs[1])
        #expect(history.contains { $0.result == .fromCache })
    }
}
