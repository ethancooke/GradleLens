import Foundation
import Testing
@testable import GradleLensCore

@Suite("Capture coverage")
struct CaptureCoverageTests {
    private let parser = EventParser()

    @Test("Automatic pre-0.2 report surfaces missing client timing, disabled trace, and unrecorded version")
    func automaticPre02Coverage() throws {
        let url = try fixtureURL("sample-scan-v2", extension: "json")
        let detail = try parser.parse(Data(contentsOf: url), path: url.path, project: "/tmp/shop")
        let summary = RunCoverageSummary(record: detail.record)

        #expect(summary.source == .automatic)
        #expect(summary.sourceLabel == "Automatic capture")
        #expect(summary.timingSourceLabel == "Task span")
        #expect(summary.collectorVersion == nil)
        #expect(summary.collectorVersionLabel == "Unrecorded (pre-0.2)")
        #expect(summary.item(for: .clientTiming)?.state == .missing)
        #expect(summary.item(for: .tasks)?.state == .observed)
        #expect(summary.item(for: .trace)?.state == .disabled)
        #expect(summary.item(for: .configuration)?.state == .missing)
        #expect(summary.item(for: .tests)?.state == .missing)
        #expect(summary.item(for: .dependencies)?.state == .missing)
        #expect(summary.compactSummary == "1 observed · 1 disabled · 4 missing")
        #expect(summary.hasGaps)
        #expect(summary.recoveryAction?.kind == .captureRun)
        #expect(summary.recoveryAction?.title == "Capture a run for client timing")
    }

    @Test("Launcher report with trace surfaces collector version 0.2.0 and no recovery nag")
    func launcherTracedCoverage() throws {
        let url = try fixtureURL("sample-scan-v3", extension: "json")
        let detail = try parser.parse(Data(contentsOf: url), path: url.path, project: "/tmp/shop")
        let summary = RunCoverageSummary(record: detail.record)

        #expect(summary.source == .launcher)
        #expect(summary.sourceLabel == "Launcher capture")
        #expect(summary.timingSourceLabel == "Client elapsed")
        #expect(summary.collectorVersion == "0.2.0")
        #expect(summary.collectorVersionLabel == "0.2.0")
        #expect(summary.item(for: .clientTiming)?.state == .observed)
        #expect(summary.item(for: .tasks)?.state == .observed)
        #expect(summary.item(for: .trace)?.state == .observed)
        #expect(summary.item(for: .configuration)?.state == .missing)
        #expect(summary.item(for: .tests)?.state == .missing)
        #expect(summary.item(for: .dependencies)?.state == .missing)
        #expect(summary.compactSummary == "3 observed · 3 missing")
        #expect(summary.recoveryAction == nil)
    }

    @Test("Legacy scan surfaces legacy labels and recommends helper update")
    func legacyScanCoverage() throws {
        let url = try fixtureURL("sample-scan", extension: "json")
        let detail = try parser.parse(Data(contentsOf: url), path: url.path, project: "/tmp/shop")
        let summary = RunCoverageSummary(record: detail.record)

        #expect(summary.source == .legacyScan)
        #expect(summary.sourceLabel == "Legacy scan")
        #expect(summary.timingSourceLabel == "Legacy estimate")
        #expect(summary.collectorVersion == nil)
        #expect(summary.collectorVersionLabel == "Not applicable")
        #expect(summary.item(for: .clientTiming)?.state == .missing)
        #expect(summary.item(for: .tasks)?.state == .observed)
        #expect(summary.item(for: .trace)?.state == .missing)
        #expect(summary.item(for: .configuration)?.state == .missing)
        #expect(summary.item(for: .tests)?.state == .missing)
        #expect(summary.item(for: .dependencies)?.state == .missing)
        #expect(summary.compactSummary == "1 observed · 5 missing")
        #expect(summary.recoveryAction?.kind == .openSettings)
        #expect(summary.recoveryAction?.title == "Update helper in Settings")
    }

    @Test("HTML profile indexed via BuildIndexer reports profile configuration coverage")
    func htmlProfileCoverage() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("GradleLens-coverage-html-\(UUID().uuidString)", isDirectory: true)
        let profileDir = root.appendingPathComponent("build/reports/profile", isDirectory: true)
        try FileManager.default.createDirectory(at: profileDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try "rootProject.name = \"html-cov\"".write(
            to: root.appendingPathComponent("settings.gradle.kts"),
            atomically: true,
            encoding: .utf8
        )
        let htmlData = try Data(contentsOf: fixtureURL("sample-profile", extension: "html"))
        try htmlData.write(to: profileDir.appendingPathComponent("profile-2026-08-17-09-30-45.html"))

        let store = try BuildHistoryStore.inMemory()
        let project = GradleProject(rootPath: root.path, name: "html-cov", lastOpenedAt: .now, source: .manual)
        try await store.upsertProject(project)
        let (result, _) = try await BuildIndexer().index(project: project, store: store)
        #expect(result.imported == 1)
        #expect(result.issues.isEmpty)

        let row = try #require(try await store.builds(forProjectID: project.id).first)
        let summary = RunCoverageSummary(record: row)

        #expect(summary.source == .profileHTML)
        #expect(summary.sourceLabel == "HTML profile")
        #expect(summary.timingSourceLabel == "Profile total")
        #expect(summary.collectorVersion == nil)
        #expect(summary.collectorVersionLabel == "Not applicable")
        #expect(summary.item(for: .clientTiming)?.state == .missing)
        #expect(summary.item(for: .tasks)?.state == .observed)
        #expect(summary.item(for: .trace)?.state == .missing)
        #expect(summary.item(for: .configuration)?.state == .observed)
        #expect(summary.item(for: .tests)?.state == .missing)
        #expect(summary.item(for: .dependencies)?.state == .missing)
        #expect(summary.compactSummary == "2 observed · 4 missing")
        #expect(summary.recoveryAction?.kind == .captureRun)
        #expect(summary.recoveryAction?.title == "Use Capture a run")
    }

    @Test("Synthetic partial, empty, conflicting, and unknown runs map to distinct recovery actions")
    func syntheticCoverageCases() throws {
        func v2JSON(
            collectorVersion: String? = "0.2.0",
            outcome: String = "succeeded",
            partial: Bool = false,
            tasks: String = "[]",
            properties: String = "null",
            scripts: String = "null"
        ) -> String {
            let versionField = collectorVersion.map { "\"collectorVersion\": \"\($0)\"," } ?? ""
            return """
            {
              "schemaVersion": 2,
              \(versionField)
              "id": "\(UUID().uuidString.lowercased())",
              "observedMs": 1787000010000,
              "outcome": "\(outcome)",
              "failure": \(outcome == "failed" ? "\"TaskSelectionException\"" : "null"),
              "partial": \(partial),
              "scriptFailed": false,
              "requests": ["verifyShop"],
              "exclusions": [],
              "directory": "",
              "gradle": "9.8.2",
              "jdk": "21.0.10",
              "flags": [],
              "branch": null,
              "commit": null,
              "projectProperties": \(properties),
              "scripts": \(scripts),
              "tasks": \(tasks)
            }
            """
        }

        func v3JSON(exitCode: Int = 0, clientFlags: String = "[]", events: String) -> Data {
            Data("""
            {
              "schemaVersion": 3,
              "startMs": 1787000000000,
              "endMs": 1787000011000,
              "exitCode": \(exitCode),
              "rerun": false,
              "flags": \(clientFlags),
              "workers": 2,
              "events": \(events)
            }
            """.utf8)
        }

        let oneTask = """
        [{"path":":a","result":"executed","startMs":1787000001000,"endMs":1787000002000,"incremental":false,"reasons":[],"changedInputs":[]}]
        """

        // Automatic failed before tasks -> empty tasks, unavailable time, capture a run.
        let failedEmpty = try parser.parse(Data(v2JSON(outcome: "failed").utf8), path: "a.json", project: "p")
        let failedSummary = RunCoverageSummary(record: failedEmpty.record)
        #expect(failedSummary.timingSourceLabel == "Time unavailable")
        #expect(failedSummary.collectorVersionLabel == "0.2.0")
        #expect(failedSummary.item(for: .tasks)?.state == .empty)
        #expect(failedSummary.item(for: .tasks)?.note == "Build failed before any tasks ran.")
        #expect(failedSummary.item(for: .trace)?.state == .disabled)
        #expect(failedSummary.recoveryAction?.kind == .captureRun)

        // Automatic succeeded with zero tasks -> partial tasks, inspect output.
        let emptySuccess = try parser.parse(Data(v2JSON(outcome: "succeeded").utf8), path: "b.json", project: "p")
        let emptySuccessSummary = RunCoverageSummary(record: emptySuccess.record)
        #expect(emptySuccessSummary.item(for: .tasks)?.state == .partial)
        #expect(emptySuccessSummary.recoveryAction?.kind == .inspectOutput)

        // Launcher dry-run without tracing -> empty tasks, disabled trace, enable tracing.
        let dryRun = try parser.parse(
            v3JSON(clientFlags: "[\"dry run\"]", events: v2JSON(outcome: "succeeded")),
            path: "c.json",
            project: "p"
        )
        let dryRunSummary = RunCoverageSummary(record: dryRun.record)
        #expect(dryRunSummary.item(for: .clientTiming)?.state == .observed)
        #expect(dryRunSummary.item(for: .tasks)?.state == .empty)
        #expect(dryRunSummary.item(for: .tasks)?.note == "Dry run recorded zero executed tasks.")
        #expect(dryRunSummary.item(for: .trace)?.state == .disabled)
        #expect(dryRunSummary.recoveryAction?.kind == .captureRun)
        #expect(dryRunSummary.recoveryAction?.title == "Enable tracing in Capture a run")

        // Launcher with --explain empty trace -> trace observed empty, no recovery action.
        let emptyTrace = try parser.parse(
            v3JSON(events: v2JSON(tasks: oneTask, properties: "[]", scripts: "[]")),
            path: "d.json",
            project: "p"
        )
        let emptyTraceSummary = RunCoverageSummary(record: emptyTrace.record)
        #expect(emptyTraceSummary.item(for: .trace)?.state == .empty)
        #expect(emptyTraceSummary.compactSummary == "2 observed · 1 empty · 3 missing")
        #expect(emptyTraceSummary.recoveryAction == nil)

        // Launcher with partial trace -> inspect output.
        let partialTrace = try parser.parse(
            v3JSON(events: v2JSON(tasks: oneTask, properties: "[\"edition\"]", scripts: "null")),
            path: "e.json",
            project: "p"
        )
        let partialTraceSummary = RunCoverageSummary(record: partialTrace.record)
        #expect(partialTraceSummary.item(for: .trace)?.state == .partial)
        #expect(partialTraceSummary.recoveryAction?.kind == .inspectOutput)

        // Launcher with client exit conflict -> partial clientTiming, inspect output.
        let conflict = try parser.parse(
            v3JSON(exitCode: 1, events: v2JSON(outcome: "succeeded", tasks: oneTask)),
            path: "f.json",
            project: "p"
        )
        let conflictSummary = RunCoverageSummary(record: conflict.record)
        #expect(conflictSummary.item(for: .clientTiming)?.state == .partial)
        #expect(conflictSummary.recoveryAction?.kind == .inspectOutput)

        // Pre-1.3 inferred launcher run with missing trace -> re-run with tracing enabled.
        var inferredContext = RunContext(basis: .client)
        inferredContext.schema = ReportContract.clientSchemaVersion
        let inferredRecord = BuildRecord(
            projectID: "p",
            startedAt: Date(timeIntervalSince1970: 100),
            duration: 5,
            outcome: .succeeded,
            requestedTasks: ["check"],
            context: inferredContext
        )
        let inferredSummary = RunCoverageSummary(record: inferredRecord)
        #expect(inferredSummary.collectorVersionLabel == "Unrecorded (pre-0.2)")
        #expect(inferredSummary.item(for: .trace)?.state == .missing)
        #expect(inferredSummary.recoveryAction?.kind == .captureRun)
        #expect(inferredSummary.recoveryAction?.title == "Re-run with tracing enabled")

        // Unknown source -> unknown label, not applicable version, inspect output.
        let unknownRecord = BuildRecord(
            projectID: "p",
            startedAt: Date(timeIntervalSince1970: 100),
            duration: 5,
            outcome: .unknown,
            requestedTasks: ["check"],
            context: RunContext(basis: .client)
        )
        let unknownSummary = RunCoverageSummary(record: unknownRecord)
        #expect(unknownSummary.sourceLabel == "Unknown source")
        #expect(unknownSummary.collectorVersionLabel == "Not applicable")
        #expect(unknownSummary.recoveryAction?.kind == .inspectOutput)
    }

    @Test("CaptureHealth exposes latest source, collector version, coverage, and primary recovery action")
    func captureHealthCoverageAndRecovery() {
        let installed = CaptureInstallStatus(path: "/h", installed: true, matchesBundled: true, legacy: false)
        let legacyHelper = CaptureInstallStatus(path: "/h", installed: true, matchesBundled: false, legacy: true)
        let modifiedHelper = CaptureInstallStatus(path: "/h", installed: true, matchesBundled: false, legacy: false)

        func makeRecord(
            time: Double,
            source: ReportSource,
            basis: TimingBasis,
            version: String? = nil,
            partial: Bool = false,
            trace: EvidenceState = .disabled
        ) -> BuildRecord {
            var context = RunContext(basis: basis)
            context.source = source
            context.schema = source == .launcher ? 3 : 2
            context.collectorVersion = version
            context.jdk = "21.0.10"
            context.partial = partial
            context.coverage = EvidenceCoverage(
                clientTiming: source == .launcher ? (partial ? .partial : .observed) : .missing,
                tasks: partial ? .partial : .observed,
                trace: trace
            )
            return BuildRecord(
                projectID: "p",
                startedAt: Date(timeIntervalSince1970: time),
                duration: 4,
                outcome: .succeeded,
                requestedTasks: ["check"],
                gradleVersion: "9.8.2",
                context: context
            )
        }

        let auto = makeRecord(time: 10, source: .automatic, basis: .span, version: nil)
        let launcherTraced = makeRecord(time: 20, source: .launcher, basis: .client, version: "0.2.0", trace: .observed)
        let partialLauncher = makeRecord(time: 30, source: .launcher, basis: .client, version: "0.2.0", partial: true, trace: .disabled)

        let review = CaptureHealth(history: [auto], status: nil, included: false, wrapper: nil, missing: false, review: true, issues: [])
        #expect(review.state == .review)
        #expect(review.recoveryAction == nil)
        #expect(review.latestSource == .automatic)
        #expect(review.latestCoverage?.collectorVersionLabel == "Unrecorded (pre-0.2)")

        let missing = CaptureHealth(history: [], status: installed, included: true, wrapper: nil, missing: true, review: false, issues: [])
        #expect(missing.state == .missing)
        #expect(missing.recoveryAction?.kind == .manageProjects)

        let off = CaptureHealth(history: [auto], status: nil, included: false, wrapper: nil, missing: false, review: false, issues: [])
        #expect(off.state == .off)
        #expect(off.recoveryAction?.kind == .openSettings)

        let outdated = CaptureHealth(history: [auto], status: legacyHelper, included: true, wrapper: nil, missing: false, review: false, issues: [])
        #expect(outdated.state == .outdated)
        #expect(outdated.recoveryAction?.kind == .openSettings)
        #expect(outdated.recoveryAction?.title == "Update helper in Settings")

        let modified = CaptureHealth(history: [auto], status: modifiedHelper, included: true, wrapper: nil, missing: false, review: false, issues: [])
        #expect(modified.state == .modified)
        #expect(modified.recoveryAction?.kind == .openSettings)
        #expect(modified.recoveryAction?.title == "Review helper in Settings")

        let scope = CaptureHealth(history: [auto], status: installed, included: false, wrapper: nil, missing: false, review: false, issues: [])
        #expect(scope.state == .scope)
        #expect(scope.recoveryAction?.kind == .manageProjects)

        let configuredNoTask = CaptureHealth(history: [launcherTraced], status: installed, included: true, wrapper: nil, missing: false, review: false, issues: [])
        #expect(configuredNoTask.state == .configured)
        #expect(configuredNoTask.latestSource == .launcher)
        #expect(configuredNoTask.latestCollectorVersion == "0.2.0")
        #expect(configuredNoTask.recoveryAction?.kind == .captureRun)

        let configuredIssues = CaptureHealth(history: [auto, launcherTraced], status: installed, included: true, wrapper: nil, missing: false, review: false, issues: ["bad.json · Unsupported capture schema 4"])
        #expect(configuredIssues.recoveryAction?.kind == .inspectOutput)
        #expect(configuredIssues.recoveryAction?.title == "Review import issues")

        let configuredPartial = CaptureHealth(history: [auto, partialLauncher], status: installed, included: true, wrapper: nil, missing: false, review: false, issues: [])
        #expect(configuredPartial.recoveryAction?.kind == .inspectOutput)
        #expect(configuredPartial.recoveryAction?.title == "Inspect original build output")

        let configuredAutoOnly = CaptureHealth(history: [auto], status: installed, included: true, wrapper: nil, missing: false, review: false, issues: [])
        #expect(configuredAutoOnly.recoveryAction?.kind == .captureRun)
        #expect(configuredAutoOnly.recoveryAction?.title == "Capture a run for client timing")

        let configuredHealthy = CaptureHealth(history: [auto, launcherTraced], status: installed, included: true, wrapper: nil, missing: false, review: false, issues: [])
        #expect(configuredHealthy.latestSource == .launcher)
        #expect(configuredHealthy.latestCollectorVersion == "0.2.0")
        #expect(configuredHealthy.recoveryAction == nil)
    }

    @Test("CaptureHealth surfaces compatible, incompatible JDK 17, unknown JVM, damaged/interrupted, and excluded states")
    func captureHealthCompatibilityStates() {
        let installed = CaptureInstallStatus(path: "/h/init.d/gradlelens.init.gradle", installed: true, matchesBundled: true, legacy: false, jarPath: "/h/gradlelens/gradlelens-collector.jar")
        let interrupted = CaptureInstallStatus(path: "/h/init.d/gradlelens.init.gradle", installed: true, matchesBundled: false, legacy: false, jarPath: "/h/gradlelens/gradlelens-collector.jar", interrupted: true, conflict: "A previous helper install or update did not finish cleanly. Repair or reinstall it in Settings.")
        let damaged = CaptureInstallStatus(path: "/h/init.d/gradlelens.init.gradle", installed: true, matchesBundled: false, legacy: false, jarPath: "/h/gradlelens/gradlelens-collector.jar", interrupted: false, conflict: "gradlelens-collector.jar differs from the bundled copy.")

        func makeRecord(jdk: String?) -> BuildRecord {
            var context = RunContext(basis: .span)
            context.source = .automatic
            context.schema = 2
            context.collectorVersion = "0.5.0"
            context.jdk = jdk
            context.coverage = EvidenceCoverage(clientTiming: .missing, tasks: .observed, trace: .disabled)
            return BuildRecord(
                projectID: "p",
                startedAt: Date(timeIntervalSince1970: 100),
                duration: 2,
                outcome: .succeeded,
                requestedTasks: ["help"],
                gradleVersion: "9.8.2",
                context: context
            )
        }

        let compatible = CaptureHealth(history: [makeRecord(jdk: "21.0.10")], status: installed, included: true, wrapper: nil, missing: false, review: false, issues: [])
        #expect(compatible.compatibility.status == .compatible)
        #expect(compatible.compatibility.observedJVM == "21.0.10")
        #expect(compatible.compatibility.observedJVMMajor == 21)
        #expect(compatible.compatibility.recoveryAction == nil)
        #expect(compatible.compatibility.detail.contains("Java 21+"))
        #expect(compatible.compatibility.detail.contains("skips capture safely"))

        let incompatible = CaptureHealth(history: [makeRecord(jdk: "17.0.19")], status: installed, included: true, wrapper: nil, missing: false, review: false, issues: [])
        #expect(incompatible.compatibility.status == .incompatibleJVM)
        #expect(incompatible.compatibility.observedJVM == "17.0.19")
        #expect(incompatible.compatibility.observedJVMMajor == 17)
        #expect(incompatible.needsAttention)
        #expect(incompatible.guidance.contains("Java 21+"))
        #expect(incompatible.compatibility.detail.contains("org.gradle.java.home"))
        #expect(incompatible.recoveryAction?.title == "Switch daemon JVM to Java 21+")
        #expect(incompatible.recoveryAction?.detail.contains("org.gradle.java.home") == true)

        let unknownNoRuns = CaptureHealth(history: [], status: installed, included: true, wrapper: nil, missing: false, review: false, issues: [])
        #expect(unknownNoRuns.compatibility.status == .unknownJVM)
        #expect(unknownNoRuns.compatibility.observedJVM == nil)
        #expect(unknownNoRuns.compatibility.observedJVMMajor == nil)
        #expect(unknownNoRuns.compatibility.title == "Daemon JVM unknown")
        #expect(unknownNoRuns.compatibility.detail.contains("./gradlew --version"))
        #expect(unknownNoRuns.compatibility.detail.contains("does not guess"))

        let unknownNilJDK = CaptureHealth(history: [makeRecord(jdk: nil)], status: installed, included: true, wrapper: nil, missing: false, review: false, issues: [])
        #expect(unknownNilJDK.compatibility.status == .unknownJVM)
        #expect(unknownNilJDK.compatibility.observedJVM == nil)
        #expect(unknownNilJDK.needsAttention)

        let interruptedHealth = CaptureHealth(history: [], status: interrupted, included: true, wrapper: nil, missing: false, review: false, issues: [])
        #expect(interruptedHealth.compatibility.status == .helperDamaged)
        #expect(interruptedHealth.needsAttention)
        #expect(interruptedHealth.compatibility.recoveryAction?.kind == .openSettings)
        #expect(interruptedHealth.compatibility.recoveryAction?.title == "Repair helper in Settings")

        let damagedHealth = CaptureHealth(history: [], status: damaged, included: true, wrapper: nil, missing: false, review: false, issues: [])
        #expect(damagedHealth.compatibility.status == .helperDamaged)
        #expect(damagedHealth.needsAttention)
        #expect(damagedHealth.compatibility.recoveryAction?.kind == .openSettings)
        #expect(damagedHealth.compatibility.recoveryAction?.title == "Review helper in Settings")

        let excludedHealth = CaptureHealth(history: [makeRecord(jdk: "21.0.10")], status: installed, included: false, wrapper: nil, missing: false, review: false, issues: [])
        #expect(excludedHealth.state == .scope)
        #expect(excludedHealth.compatibility.status == .excluded)
        #expect(excludedHealth.compatibility.detail.contains("excluded projects"))
        #expect(excludedHealth.compatibility.recoveryAction?.kind == .manageProjects)
    }
}
