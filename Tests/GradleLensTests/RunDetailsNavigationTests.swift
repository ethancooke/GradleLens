import Foundation
import Testing

@testable import GradleLens
@testable import GradleLensCore

@Suite("Run details navigation")
@MainActor
struct RunDetailsNavigationTests {
    private func makeFixtureProject() throws -> (root: URL, runsDir: URL, runA: UUID, runB: UUID) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("GradleLens-nav-\(UUID().uuidString)", isDirectory: true)
        let runsDir = root.appendingPathComponent(".gradle/gradlelens/runs", isDirectory: true)
        try FileManager.default.createDirectory(at: runsDir, withIntermediateDirectories: true)
        try "rootProject.name = \"nav-demo\"".write(
            to: root.appendingPathComponent("settings.gradle.kts"),
            atomically: true,
            encoding: .utf8
        )
        let runA = UUID(uuidString: "aaaaaaaa-1111-4222-8333-444444444441")!
        let runB = UUID(uuidString: "bbbbbbbb-1111-4222-8333-444444444442")!
        try writeLauncherRun(id: runA, startMs: 1_787_000_000_000, durationMs: 4_000, to: runsDir, name: "scan-a.json")
        try writeLauncherRun(id: runB, startMs: 1_787_000_100_000, durationMs: 7_000, to: runsDir, name: "scan-b.json")
        return (root, runsDir, runA, runB)
    }

    private func writeLauncherRun(
        id: UUID,
        startMs: Int64,
        durationMs: Int64,
        to runsDir: URL,
        name: String
    ) throws {
        let endMs = startMs + durationMs
        let taskStart = startMs + 500
        let taskEnd = endMs - 500
        let json = """
        {
          "schemaVersion": 3,
          "startMs": \(startMs),
          "endMs": \(endMs),
          "exitCode": 0,
          "rerun": false,
          "flags": ["build cache"],
          "workers": 4,
          "events": {
            "schemaVersion": 2,
            "collectorVersion": "\(ReportContract.collectorVersion)",
            "id": "\(id.uuidString.lowercased())",
            "observedMs": \(taskEnd),
            "outcome": "succeeded",
            "failure": null,
            "partial": false,
            "scriptFailed": false,
            "requests": ["check"],
            "exclusions": [],
            "directory": "",
            "gradle": "9.8.2",
            "jdk": "21.0.10",
            "flags": [],
            "branch": "main",
            "commit": null,
            "projectProperties": [],
            "scripts": [],
            "tasks": [
              {"path": ":app:compile", "result": "executed", "startMs": \(taskStart), "endMs": \(taskEnd), "incremental": false, "reasons": [], "changedInputs": []}
            ]
          }
        }
        """
        try json.write(
            to: runsDir.appendingPathComponent(name),
            atomically: true,
            encoding: .utf8
        )
    }

    private func makeViewModel() throws -> AppViewModel {
        let store = try BuildHistoryStore.inMemory()
        return AppViewModel(
            store: store,
            autoImportIDERecents: false,
            promptsForCapture: false,
            defaults: UserDefaults(suiteName: "GradleLensNavTests-\(UUID().uuidString)")!
        )
    }

    @Test("Preserves selection, comparison direction A to B, filters, and trend return route across refresh")
    func preservesForwardComparisonFiltersAndReturnRouteAcrossRefresh() async throws {
        let fixture = try makeFixtureProject()
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let viewModel = try makeViewModel()
        await viewModel.bootstrap()
        await viewModel.openProject(at: fixture.root)
        #expect(viewModel.builds.count == 2)

        viewModel.showTrends(for: "check")
        #expect(viewModel.showingTrends)

        await viewModel.openTrendRun(fixture.runB)
        #expect(viewModel.section == .runs)
        #expect(viewModel.returningToTrend)
        #expect(viewModel.selectedBuildID == fixture.runB)

        viewModel.searchText = "check"
        viewModel.outcomeFilter = .succeeded
        viewModel.taskSearch = ":app:compile"
        viewModel.taskResultFilter = .executed

        await viewModel.markForCompare(fixture.runA)
        await viewModel.markForCompare(fixture.runB)
        #expect(viewModel.comparison?.baseline.id == fixture.runA)
        #expect(viewModel.comparison?.candidate.id == fixture.runB)

        let runC = UUID(uuidString: "cccccccc-1111-4222-8333-444444444443")!
        try writeLauncherRun(id: runC, startMs: 1_787_000_200_000, durationMs: 5_000, to: fixture.runsDir, name: "scan-c.json")
        await viewModel.refresh()

        #expect(viewModel.builds.count == 3)
        #expect(viewModel.selectedBuildID == fixture.runB)
        #expect(viewModel.compareBaselineID == fixture.runA)
        #expect(viewModel.compareCandidateID == fixture.runB)
        #expect(viewModel.comparison?.baseline.id == fixture.runA)
        #expect(viewModel.comparison?.candidate.id == fixture.runB)
        #expect(viewModel.searchText == "check")
        #expect(viewModel.outcomeFilter == .succeeded)
        #expect(viewModel.taskSearch == ":app:compile")
        #expect(viewModel.taskResultFilter == .executed)
        #expect(viewModel.section == .runs)
        #expect(viewModel.returningToTrend)

        viewModel.showTrends()
        #expect(viewModel.showingTrends)
        #expect(!viewModel.returningToTrend)
    }

    @Test("Preserves swapped comparison direction B to A across refresh")
    func preservesSwappedComparisonDirectionAcrossRefresh() async throws {
        let fixture = try makeFixtureProject()
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let viewModel = try makeViewModel()
        await viewModel.bootstrap()
        await viewModel.openProject(at: fixture.root)
        await viewModel.selectBuild(fixture.runB)

        await viewModel.markForCompare(fixture.runA)
        await viewModel.markForCompare(fixture.runB)
        await viewModel.swapComparison()
        #expect(viewModel.compareBaselineID == fixture.runB)
        #expect(viewModel.compareCandidateID == fixture.runA)
        #expect(viewModel.comparison?.baseline.id == fixture.runB)
        #expect(viewModel.comparison?.candidate.id == fixture.runA)

        let runC = UUID(uuidString: "dddddddd-1111-4222-8333-444444444444")!
        try writeLauncherRun(id: runC, startMs: 1_787_000_200_000, durationMs: 3_000, to: fixture.runsDir, name: "scan-c.json")
        await viewModel.refresh()

        #expect(viewModel.builds.count == 3)
        #expect(viewModel.selectedBuildID == fixture.runB)
        #expect(viewModel.compareBaselineID == fixture.runB)
        #expect(viewModel.compareCandidateID == fixture.runA)
        #expect(viewModel.comparison?.baseline.id == fixture.runB)
        #expect(viewModel.comparison?.candidate.id == fixture.runA)
    }
}
