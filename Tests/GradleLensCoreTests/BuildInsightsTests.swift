import Foundation
import Testing
@testable import GradleLensCore

@Suite("Build insights and capture health")
struct BuildInsightsTests {
    private func record(_ n: Int, _ duration: Double = 10, outcome: BuildOutcome = .succeeded,
                        branch: String = "main", basis: TimingBasis = .client, partial: Bool = false,
                        project: String = "p", tasks: [String] = ["check"]) -> BuildRecord {
        var context = RunContext(basis: basis)
        context.schema = basis == .client ? 3 : basis == .span ? 2 : nil
        context.jdk = "21.0.10"
        context.partial = partial
        if outcome == .failed { context.failedTasks = [":compile"] }
        return BuildRecord(projectID: project, startedAt: Date(timeIntervalSince1970: Double(n) * 1000),
                           duration: duration, outcome: outcome, requestedTasks: tasks, gradleVersion: "9.8.2",
                           gitBranch: branch, context: context)
    }

    private func analyze(_ run: BuildRecord, _ rows: [BuildRecord]) -> BuildInsights? {
        BuildInsights.analyze(BuildDetail(record: run, report: nil), history: rows) { BuildDetail(record: $0, report: nil) }
    }

    @Test func sameSettingsAndNoFutureLeakage() throws {
        let run = record(50, 17)
        let base = (0..<6).map { record($0) }
        let invalid = [record(40, basis: .span), record(41, basis: .profile), record(42, outcome: .failed),
                       record(43, outcome: .unknown), record(44, partial: true), record(45, project: "other"),
                       record(46, tasks: ["clean"]), record(47, branch: "topic"), record(50), record(55)]
        let result = try #require(analyze(run, invalid + base + [run]))
        #expect(result.baseline.map(\.id) == base.reversed().map(\.id))
        #expect(result.changedSettings == ["branch"])
        #expect(result.findings.isEmpty)
        #expect(result.slow && !result.sustained && result.threshold == 12)
        for row in invalid.prefix(5).dropFirst() { #expect(analyze(row, base) == nil) }
        #expect(analyze(record(50, 15, basis: .span), base)?.median == nil)
    }

    @Test func minimumSamplesVariabilityAndPersistence() throws {
        let regular = (0..<25).map { record($0) }
        #expect(analyze(record(4, 100), regular)?.slow == false)
        #expect(analyze(record(25, 12), regular)?.slow == false)
        let noisy = [4, 7, 10, 13, 18].enumerated().map { record($0.offset, Double($0.element)) }
        #expect(analyze(record(26, 18), noisy)?.slow == false)
        let high = [record(25, 20), record(26, 20)]
        let spike = try #require(analyze(record(27, 20), regular + high))
        #expect(spike.sustained && spike.baseline.count == 20)
        #expect(spike.baseline.first?.id == regular.last?.id)
        #expect(spike.baseline.contains { $0.id == spike.representative?.id })
        #expect(analyze(record(27, 10), regular + high)?.sustained == false)
    }

    private func detail(_ run: BuildRecord, tasks: [ProfileTask]) -> BuildDetail {
        let summary = ProfileSummary(totalBuildTime: run.duration, startup: 0, settingsAndBuildSrc: 0,
                                     loadingProjects: 0, configuringProjects: 0, artifactTransforms: 0, taskExecution: 0)
        return BuildDetail(record: run, report: ProfileReport(sourcePath: "", startedAt: run.startedAt, requestedTasks: ["check"],
            summary: summary, configuration: [], dependencyResolution: [], artifactTransforms: [], projectTotals: [], tasks: tasks))
    }

    @Test func intervalChangesRequireMeasuredTasks() throws {
        let old = (0..<6).map { record($0) }
        let earlier = [ProfileTask(path: ":x", duration: 8, result: .executed, startOffset: 1)]
        let current = detail(record(8, 19), tasks: [
            ProfileTask(path: ":x", duration: 8, result: .executed, startOffset: 3),
            ProfileTask(path: ":new", duration: 1, result: .executed, startOffset: 15)
        ])
        let result = try #require(BuildInsights.analyze(current, history: old) { detail($0, tasks: earlier) })
        #expect(Set(result.findings.map(\.kind)) == [.before, .after, .gaps, .newTask, .hotspot])
        let sparse = try #require(BuildInsights.analyze(current, history: old) { row in
            row.id == old.first?.id ? detail(row, tasks: earlier) : BuildDetail(record: row, report: nil)
        })
        #expect(sparse.findings.isEmpty)
        let span = detail(record(8, 13, basis: .span), tasks: current.report?.tasks ?? [])
        let tasksOnly = try #require(BuildInsights.analyze(span, history: (0..<6).map { record($0, basis: .span) }) {
            detail($0, tasks: earlier)
        })
        #expect(!tasksOnly.findings.contains { $0.kind == .before || $0.kind == .after })
    }

    @Test func signedElapsedAccounting() throws {
        let original = detail(record(1, 10), tasks: [
            ProfileTask(path: ":a", duration: 6, result: .executed, startOffset: 1),
            ProfileTask(path: ":b", duration: 4, result: .executed, startOffset: 2),
            ProfileTask(path: ":c", duration: 2, result: .executed, startOffset: 3)
        ])
        let updated = detail(record(2, 15), tasks: [
            ProfileTask(path: ":a", duration: 5, result: .executed, startOffset: 2),
            ProfileTask(path: ":b", duration: 4, result: .executed, startOffset: 8),
            ProfileTask(path: ":d", duration: 1, result: .executed, startOffset: 12)
        ])
        let change = try #require(ElapsedChange(baseline: original, candidate: updated))
        #expect(change.parts.first { $0.kind == .overlap }?.delta == 6)
        #expect(change.parts.first { $0.kind == .gaps }?.delta == 1)
        #expect(change.parts.first { $0.kind == .before }?.delta == 1)
        #expect(change.parts.first { $0.kind == .after }?.delta == -1)
        #expect(change.parts.first { $0.removed }?.delta == -2)
        #expect(change.parts.reduce(0) { $0 + $1.delta } == 5)
        let swapped = try #require(ElapsedChange(baseline: updated, candidate: original))
        #expect(swapped.parts.reduce(0) { $0 + $1.delta } == -5)
        let missing = detail(record(2), tasks: [ProfileTask(path: ":b", duration: 2, result: .executed)])
        #expect(ElapsedChange(baseline: original, candidate: missing) == nil)
        let span = detail(record(2, 10, basis: .span), tasks: original.report?.tasks ?? [])
        #expect(ElapsedChange(baseline: original, candidate: span) == nil)
        let partial = detail(record(2, partial: true), tasks: original.report?.tasks ?? [])
        #expect(ElapsedChange(baseline: original, candidate: partial) == nil)
    }

    @Test func scopedOverview() throws {
        let rows = [record(0), record(1, outcome: .failed), record(2, outcome: .failed),
                    record(3, outcome: .failed, tasks: ["other"]), record(4, basis: .span),
                    record(5, outcome: .unknown, basis: .profile), record(6, partial: true), record(7, project: "other")]
        let overview = ProjectOverview(history: rows, projectID: "p", command: nil, range: .init(preset: .all))
        #expect(overview.runs.count == 7 && overview.unknown == 1 && overview.failed == 3)
        #expect(overview.clientCount == 4 && overview.elapsed == 40)
        #expect(overview.matched.map(\.id) == [rows[4].id])
        #expect(overview.series?.metric == .span)
        #expect(overview.failures.count == 1 && overview.failures.first?.count == 2)
        let short = ProjectOverview(history: rows, projectID: "p", command: nil,
            range: .init(preset: .custom, customStart: rows[3].startedAt, customEnd: rows[4].startedAt))
        #expect(short.failures.isEmpty && short.runs.count == 2)
    }

    @Test func prioritizeSlowCommandOverExpensiveCommand() throws {
        let baseline = (0..<6).map { record($0) }
        let history = baseline + [record(8, 16), record(9, 500, tasks: ["release"]), record(10, outcome: .failed)]
        let range = TrendRange(preset: .custom, customStart: history[6].startedAt, customEnd: history.last!.startedAt)
        let overview = ProjectOverview(history: history, projectID: "p", command: nil, range: range)
        #expect(overview.commands.first?.key == "release")
        #expect(overview.focus == "check")
        #expect(overview.matched.count == 1)
        #expect(overview.slowCommands.first?.baseline.count == 6)
        let manual = ProjectOverview(history: history, projectID: "p", command: "release", range: range)
        #expect(manual.focus == "release" && manual.slowCommands.count == 1)
    }

    @Test func projectListMustMatchInstalledHelper() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let installer = CaptureScriptInstaller(homeDirectory: root, environment: [:])
        try installer.install()
        let status = installer.status()
        #expect(!installer.includesProject(root.path))
        func health() -> CaptureHealth {
            CaptureHealth(history: [record(1)], status: status, included: installer.includesProject(root.path),
                          wrapper: nil, missing: false, review: false, issues: [])
        }
        #expect(health().state == .scope)
        try installer.syncIncludedProjects([root.path])
        #expect(health().state == .configured && health().tested)
        #expect(health().lastTaskReport == nil && health().needsAttention)
        try installer.syncIncludedProjects([])
        #expect(health().state == .scope)
    }

    @Test func partialAndLegacyHealth() {
        let status = CaptureInstallStatus(path: "", installed: true, matchesBundled: false, legacy: true)
        let health = CaptureHealth(history: [record(5, partial: true), record(1, basis: .span), record(10, basis: .profile)],
                                   status: status, included: true, wrapper: nil, missing: false, review: false, issues: ["bad file"])
        #expect(health.latest?.context.partial == true && health.partialCount == 1)
        #expect(health.lastTaskReport?.context.schema == 2)
        #expect(health.state == .outdated && health.needsAttention)
    }
}
