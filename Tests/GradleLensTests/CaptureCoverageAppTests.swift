import Foundation
import Testing

@testable import GradleLens
@testable import GradleLensCore

@Suite("CaptureCoverageApp")
@MainActor
struct CaptureCoverageAppTests {
    @Test("Indexes automatic, launcher, partial, and legacy reports and populates health and selected coverage")
    func populatesHealthAndSelectedBuildCoverage() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("GradleLens-cov-app-\(UUID().uuidString)", isDirectory: true)
        let runsDir = root.appendingPathComponent(".gradle/gradlelens/runs", isDirectory: true)
        let legacyDir = root.appendingPathComponent("build/reports/gradlelens", isDirectory: true)
        try FileManager.default.createDirectory(at: runsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: legacyDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try "rootProject.name = \"cov-app\"".write(
            to: root.appendingPathComponent("settings.gradle.kts"),
            atomically: true,
            encoding: .utf8
        )

        let autoID = UUID(uuidString: "11111111-2222-4333-8444-555555555551")!
        let launcherID = UUID(uuidString: "22222222-3333-4444-8555-666666666662")!
        let partialID = UUID(uuidString: "33333333-4444-4555-8666-777777777773")!

        let automatic = """
        {
          "schemaVersion": 2,
          "id": "\(autoID.uuidString.lowercased())",
          "observedMs": 1787000010000,
          "outcome": "succeeded",
          "failure": null,
          "partial": false,
          "scriptFailed": false,
          "requests": ["check"],
          "exclusions": [],
          "directory": "",
          "gradle": "9.8.2",
          "jdk": "21.0.10",
          "flags": ["configuration cache"],
          "branch": "main",
          "commit": null,
          "projectProperties": null,
          "scripts": null,
          "tasks": [
            {"path": ":app:check", "result": "executed", "startMs": 1787000001000, "endMs": 1787000003000, "incremental": false, "reasons": [], "changedInputs": []}
          ]
        }
        """
        let launcher = """
        {
          "schemaVersion": 3,
          "startMs": 1787000100000,
          "endMs": 1787000108000,
          "exitCode": 0,
          "rerun": false,
          "flags": ["build cache"],
          "workers": 4,
          "events": {
            "schemaVersion": 2,
            "collectorVersion": "0.2.0",
            "id": "\(launcherID.uuidString.lowercased())",
            "observedMs": 1787000107000,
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
            "projectProperties": ["edition"],
            "scripts": [],
            "tasks": [
              {"path": ":app:check", "result": "executed", "startMs": 1787000101000, "endMs": 1787000105000, "incremental": false, "reasons": [], "changedInputs": []}
            ]
          }
        }
        """
        let partial = """
        {
          "schemaVersion": 2,
          "collectorVersion": "0.2.0",
          "id": "\(partialID.uuidString.lowercased())",
          "observedMs": 1787000205000,
          "outcome": "succeeded",
          "failure": null,
          "partial": true,
          "scriptFailed": false,
          "requests": ["check"],
          "exclusions": [],
          "directory": "",
          "gradle": "9.8.2",
          "jdk": "21.0.10",
          "flags": [],
          "branch": "main",
          "commit": null,
          "projectProperties": null,
          "scripts": null,
          "tasks": [
            {"path": ":app:check", "result": "executed", "startMs": 1787000201000, "endMs": 1787000203000, "incremental": false, "reasons": [], "changedInputs": []}
          ]
        }
        """
        let legacy = """
        {
          "schemaVersion": 1,
          "source": "gradlelens-init",
          "startedAt": "2026-08-17T09:00:00-04:00",
          "finishedAt": "2026-08-17T09:00:10-04:00",
          "durationSeconds": 10.0,
          "outcome": "succeeded",
          "requestedTasks": ["check"],
          "excludedTasks": [],
          "gradleVersion": "9.7.0",
          "rootDir": "\(root.path)",
          "configurationCacheRequested": false,
          "tasks": [
            {"path": ":app:check", "durationSeconds": 5.0, "startOffsetSeconds": 1.0, "result": "executed"}
          ]
        }
        """

        try automatic.write(to: runsDir.appendingPathComponent("scan-auto.json"), atomically: true, encoding: .utf8)
        try launcher.write(to: runsDir.appendingPathComponent("scan-launcher.json"), atomically: true, encoding: .utf8)
        try partial.write(to: runsDir.appendingPathComponent("scan-partial.json"), atomically: true, encoding: .utf8)
        try legacy.write(to: legacyDir.appendingPathComponent("scan-legacy.json"), atomically: true, encoding: .utf8)

        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("GradleLens-cov-home-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let installer = CaptureScriptInstaller(homeDirectory: home, environment: [:])
        try installer.install()
        try installer.syncIncludedProjects([root.path])

        let store = try BuildHistoryStore.inMemory()
        let viewModel = AppViewModel(
            store: store,
            captureInstaller: installer,
            autoImportIDERecents: false,
            promptsForCapture: false,
            defaults: UserDefaults(suiteName: "GradleLensTests-\(UUID().uuidString)")!
        )
        await viewModel.bootstrap()
        await viewModel.openProject(at: root)

        #expect(viewModel.builds.count == 4)
        #expect(viewModel.importIssues.isEmpty)

        let health = viewModel.health
        #expect(health.state == .configured)
        #expect(health.latest?.id == partialID)
        #expect(health.latestSource == .automatic)
        #expect(health.latestCollectorVersion == "0.2.0")
        #expect(health.partialCount == 1)
        #expect(health.needsAttention)
        #expect(health.recoveryAction?.kind == .inspectOutput)

        await viewModel.selectBuild(autoID)
        let autoSummary = RunCoverageSummary(record: try #require(viewModel.selectedDetail?.record))
        #expect(autoSummary.sourceLabel == "Automatic capture")
        #expect(autoSummary.timingSourceLabel == "Task span")
        #expect(autoSummary.collectorVersionLabel == "Unrecorded (pre-0.2)")
        #expect(autoSummary.recoveryAction?.kind == .captureRun)

        await viewModel.selectBuild(launcherID)
        let launcherSummary = RunCoverageSummary(record: try #require(viewModel.selectedDetail?.record))
        #expect(launcherSummary.sourceLabel == "Launcher capture")
        #expect(launcherSummary.timingSourceLabel == "Client elapsed")
        #expect(launcherSummary.collectorVersionLabel == "0.2.0")
        #expect(launcherSummary.item(for: .trace)?.state == .observed)
        #expect(launcherSummary.recoveryAction == nil)

        await viewModel.selectBuild(partialID)
        let partialSummary = RunCoverageSummary(record: try #require(viewModel.selectedDetail?.record))
        #expect(partialSummary.item(for: .tasks)?.state == .partial)
        #expect(partialSummary.recoveryAction?.kind == .inspectOutput)

        let legacyRecord = try #require(viewModel.builds.first { $0.context.reportSource == .legacyScan })
        await viewModel.selectBuild(legacyRecord.id)
        let legacySummary = RunCoverageSummary(record: try #require(viewModel.selectedDetail?.record))
        #expect(legacySummary.sourceLabel == "Legacy scan")
        #expect(legacySummary.timingSourceLabel == "Legacy estimate")
        #expect(legacySummary.collectorVersionLabel == "Not applicable")
        #expect(legacySummary.recoveryAction?.kind == .openSettings)
    }

    @Test("Review mode suppresses capture recovery actions")
    func reviewModeHealth() async throws {
        let store = try BuildHistoryStore.inMemory()
        let viewModel = AppViewModel(
            store: store,
            autoImportIDERecents: false,
            promptsForCapture: false,
            reviewMode: true,
            defaults: UserDefaults(suiteName: "GradleLensTests-\(UUID().uuidString)")!
        )
        await viewModel.bootstrap()
        #expect(viewModel.health.state == .review)
        #expect(viewModel.health.recoveryAction == nil)
        #expect(viewModel.health.compatibility.recoveryAction == nil)
    }

    @Test("Health surfaces compatible JDK 21, incompatible JDK 17, unknown daemon JVM, interrupted helper, and excluded project")
    func compatibilityStatesInAppViewModel() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("GradleLens-compat-app-\(UUID().uuidString)", isDirectory: true)
        let runsDir = root.appendingPathComponent(".gradle/gradlelens/runs", isDirectory: true)
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("GradleLens-compat-home-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: runsDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: home)
        }
        try "rootProject.name = \"compat-app\"".write(
            to: root.appendingPathComponent("settings.gradle"),
            atomically: true,
            encoding: .utf8
        )

        let installer = CaptureScriptInstaller(homeDirectory: home, environment: [:])
        try installer.install()
        try installer.syncIncludedProjects([root.path])

        let store = try BuildHistoryStore.inMemory()
        let viewModel = AppViewModel(
            store: store,
            captureInstaller: installer,
            autoImportIDERecents: false,
            promptsForCapture: false,
            defaults: UserDefaults(suiteName: "GradleLensTests-\(UUID().uuidString)")!
        )
        await viewModel.bootstrap()
        await viewModel.openProject(at: root)

        #expect(viewModel.health.state == .configured)
        #expect(viewModel.health.compatibility.status == .unknownJVM)
        #expect(viewModel.health.compatibility.observedJVM == nil)
        #expect(viewModel.health.compatibility.detail.contains("./gradlew --version"))

        let report21 = """
        {
          "schemaVersion": 2,
          "collectorVersion": "0.5.0",
          "id": "aaaaaaaa-1111-4111-8111-aaaaaaaaaaa1",
          "observedMs": 1787000010000,
          "outcome": "succeeded",
          "failure": null,
          "partial": false,
          "scriptFailed": false,
          "requests": ["help"],
          "exclusions": [],
          "directory": "",
          "gradle": "9.8.2",
          "jdk": "21.0.10",
          "flags": [],
          "branch": null,
          "commit": null,
          "tasks": [
            {"path": ":help", "result": "executed", "startMs": 1787000001000, "endMs": 1787000002000, "incremental": false, "reasons": [], "changedInputs": []}
          ]
        }
        """
        try report21.write(to: runsDir.appendingPathComponent("scan-jdk21.json"), atomically: true, encoding: .utf8)
        await viewModel.refresh()
        #expect(viewModel.health.compatibility.status == .compatible)
        #expect(viewModel.health.compatibility.observedJVMMajor == 21)

        let report17 = """
        {
          "schemaVersion": 2,
          "collectorVersion": "0.5.0",
          "id": "bbbbbbbb-2222-4222-8222-bbbbbbbbbbb2",
          "observedMs": 1787000020000,
          "outcome": "succeeded",
          "failure": null,
          "partial": false,
          "scriptFailed": false,
          "requests": ["help"],
          "exclusions": [],
          "directory": "",
          "gradle": "9.8.2",
          "jdk": "17.0.19",
          "flags": [],
          "branch": null,
          "commit": null,
          "tasks": [
            {"path": ":help", "result": "executed", "startMs": 1787000011000, "endMs": 1787000012000, "incremental": false, "reasons": [], "changedInputs": []}
          ]
        }
        """
        try report17.write(to: runsDir.appendingPathComponent("scan-jdk17.json"), atomically: true, encoding: .utf8)
        await viewModel.refresh()
        #expect(viewModel.health.compatibility.status == .incompatibleJVM)
        #expect(viewModel.health.compatibility.observedJVM == "17.0.19")
        #expect(viewModel.health.compatibility.observedJVMMajor == 17)
        #expect(viewModel.health.needsAttention)
        #expect(viewModel.health.recoveryAction?.title == "Switch daemon JVM to Java 21+")

        try installer.syncIncludedProjects([])
        await viewModel.refresh()
        #expect(viewModel.health.state == .scope)
        #expect(viewModel.health.compatibility.status == .excluded)

        try installer.syncIncludedProjects([root.path])
        try FileManager.default.removeItem(at: installer.collectorJarURL())
        await viewModel.refresh()
        #expect(viewModel.health.state == .outdated)
        #expect(viewModel.health.compatibility.status == .helperDamaged)
        #expect(viewModel.health.compatibility.recoveryAction?.title == "Repair helper in Settings")
    }
}
