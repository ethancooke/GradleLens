import CryptoKit
import Foundation
import Testing
@testable import GradleLensCore

@Suite("Input comparison")
struct InputComparisonTests {
    private func record(
        _ index: Int,
        project: String = "demo",
        duration: TimeInterval = 1.0,
        traceState: EvidenceState = .observed
    ) -> BuildRecord {
        var context = RunContext(basis: .client)
        context.schema = 3
        context.coverage = EvidenceCoverage(
            clientTiming: .observed,
            tasks: .observed,
            trace: traceState
        )
        return BuildRecord(
            projectID: project,
            startedAt: Date(timeIntervalSince1970: Double(index) * 1000),
            duration: duration,
            outcome: .succeeded,
            requestedTasks: ["checkStore"],
            gradleVersion: "9.8.2",
            gitBranch: "main",
            context: context
        )
    }

    private func script(_ file: String = "build.gradle.kts", _ content: String) -> BuildTrace.Script {
        BuildTrace.Script(
            file: file,
            sha256: Data(SHA256.hash(data: Data(content.utf8))).base64EncodedString(),
            markers: []
        )
    }

    private func detail(
        _ run: BuildRecord,
        tasks: [ProfileTask] = [],
        trace: BuildTrace? = nil
    ) -> BuildDetail {
        let summary = ProfileSummary(
            totalBuildTime: run.duration,
            startup: 0,
            settingsAndBuildSrc: 0,
            loadingProjects: 0,
            configuringProjects: 0,
            artifactTransforms: 0,
            taskExecution: run.duration
        )
        return BuildDetail(
            record: run,
            report: ProfileReport(
                sourcePath: "",
                startedAt: run.startedAt,
                requestedTasks: run.requestedTasks,
                summary: summary,
                configuration: [],
                dependencyResolution: [],
                artifactTransforms: [],
                projectTotals: [],
                tasks: tasks,
                trace: trace
            )
        )
    }

    private func makeTempProject() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gradlelens-input-cmp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Compares controlled -P property additions, removals, and reverts")
    func propertyChangeAndRevert() throws {
        let scriptA = script("build.gradle.kts", "val edition = providers.gradleProperty(\"edition\")")
        let run1 = detail(
            record(1),
            trace: BuildTrace(properties: ["profile"], scripts: [scriptA])
        )
        let run2 = detail(
            record(2),
            trace: BuildTrace(properties: ["profile", "edition"], scripts: [scriptA])
        )
        let run3 = detail(
            record(3),
            trace: BuildTrace(properties: ["profile"], scripts: [scriptA])
        )

        let added = InputComparison.compare(baseline: run1, candidate: run2, intermediateRunCount: 0)
        #expect(added.pairChanges.coverage == .observed)
        #expect(added.pairChanges.hasObservedDifference)
        #expect(added.pairChanges.changedProperties.map(\.name) == ["edition"])
        #expect(added.pairChanges.changedProperties.map(\.status) == [.added])
        #expect(added.pairChanges.unchangedProperties.map(\.name) == ["profile"])

        let removed = InputComparison.compare(baseline: run2, candidate: run3, intermediateRunCount: 0)
        #expect(removed.pairChanges.changedProperties.map(\.name) == ["edition"])
        #expect(removed.pairChanges.changedProperties.map(\.status) == [.removed])
        #expect(removed.pairChanges.unchangedProperties.map(\.name) == ["profile"])

        let reverted = InputComparison.compare(baseline: run1, candidate: run3, intermediateRunCount: 1)
        #expect(reverted.pairChanges.coverage == .observed)
        #expect(!reverted.pairChanges.hasObservedDifference)
        #expect(reverted.pairChanges.changedProperties.isEmpty)
        #expect(reverted.pairChanges.unchangedProperties.map(\.name) == ["profile"])
        #expect(reverted.isAdjacentPair == false)
    }

    @Test("Fingerprints controlled files across change and revert and rejects unsafe paths")
    func fileFingerprintChangeRevertAndValidation() throws {
        let root = try makeTempProject()
        defer { try? FileManager.default.removeItem(at: root) }

        let configDir = root.appendingPathComponent("config", isDirectory: true)
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        let configFile = configDir.appendingPathComponent("edition.txt")
        let originalBytes = "blue\n"
        try originalBytes.write(to: configFile, atomically: true, encoding: .utf8)

        let fp1 = try InputFingerprinter.fingerprint(files: ["config/edition.txt"], in: root.path)
        #expect(fp1.count == 1)
        #expect(fp1[0].byteCount == originalBytes.utf8.count)
        #expect(fp1[0].valid)

        try "green\n".write(to: configFile, atomically: true, encoding: .utf8)
        let fp2 = try InputFingerprinter.fingerprint(files: ["config/edition.txt"], in: root.path)
        #expect(fp2[0].sha256 != fp1[0].sha256)

        try originalBytes.write(to: configFile, atomically: true, encoding: .utf8)
        let fp3 = try InputFingerprinter.fingerprint(files: ["config/edition.txt"], in: root.path)
        #expect(fp3[0].sha256 == fp1[0].sha256)

        let run1 = detail(record(1), trace: BuildTrace(properties: [], scripts: []))
        let run2 = detail(record(2), trace: BuildTrace(properties: [], scripts: []))
        let run3 = detail(record(3), trace: BuildTrace(properties: [], scripts: []))

        let changed = InputComparison.compare(
            baseline: run1,
            candidate: run2,
            baselineFingerprints: fp1,
            candidateFingerprints: fp2
        )
        #expect(changed.pairChanges.changedFiles.count == 1)
        #expect(changed.pairChanges.changedFiles[0].status == .changed)
        #expect(changed.pairChanges.changedFiles[0].path == "config/edition.txt")

        let revertedBack = InputComparison.compare(
            baseline: run2,
            candidate: run3,
            baselineFingerprints: fp2,
            candidateFingerprints: fp3
        )
        #expect(revertedBack.pairChanges.changedFiles.map(\.status) == [.changed])

        let matchesOriginal = InputComparison.compare(
            baseline: run1,
            candidate: run3,
            baselineFingerprints: fp1,
            candidateFingerprints: fp3
        )
        #expect(matchesOriginal.pairChanges.changedFiles.isEmpty)
        #expect(matchesOriginal.pairChanges.unchangedFiles.map(\.status) == [.unchanged])

        // Reject sensitive names.
        for badName in ["signing.properties", "api_token.txt", "secrets/config.txt", ".env", "private.key", "../outside.txt", "/etc/hosts"] {
            #expect(!InputFingerprint.isSafeRelativePath(badName))
            let sensitiveURL = root.appendingPathComponent("signing.properties")
            try "fake".write(to: sensitiveURL, atomically: true, encoding: .utf8)
            #expect(throws: GradleLensError.self) {
                try InputFingerprinter.fingerprint(files: [badName], in: root.path)
            }
        }

        // Reject symlinked file.
        let linkURL = configDir.appendingPathComponent("linked.txt")
        try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: configFile)
        #expect(throws: GradleLensError.self) {
            try InputFingerprinter.fingerprint(files: ["config/linked.txt"], in: root.path)
        }

        // Reject symlinked parent directory.
        let outsideDir = try makeTempProject()
        defer { try? FileManager.default.removeItem(at: outsideDir) }
        try "escape".write(to: outsideDir.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
        let dirLink = root.appendingPathComponent("escape")
        try FileManager.default.createSymbolicLink(at: dirLink, withDestinationURL: outsideDir)
        #expect(throws: GradleLensError.self) {
            try InputFingerprinter.fingerprint(files: ["escape/file.txt"], in: root.path)
        }

        // Reject oversized file (> 256 KiB).
        let hugeURL = configDir.appendingPathComponent("large.txt")
        try Data(repeating: 65, count: InputFingerprint.maxByteCount + 1).write(to: hugeURL)
        #expect(throws: GradleLensError.self) {
            try InputFingerprinter.fingerprint(files: ["config/large.txt"], in: root.path)
        }
    }

    @Test("Never emits false additions or removals when trace data is missing")
    func missingTraceCoverage() {
        let traceA = BuildTrace(properties: ["edition"], scripts: [script("build.gradle", "v1")])
        let withTrace1 = detail(record(1, traceState: .observed), trace: traceA)
        let withTrace2 = detail(record(2, traceState: .observed), trace: traceA)
        let noTrace1 = detail(record(1, traceState: .disabled), trace: nil)
        let noTrace2 = detail(record(2, traceState: .disabled), trace: nil)

        let missingA = InputComparison.compare(baseline: noTrace1, candidate: withTrace2)
        #expect(missingA.pairChanges.coverage == .missingOnBaseline)
        #expect(missingA.pairChanges.propertyDiffs.isEmpty)
        #expect(missingA.pairChanges.fileDiffs.isEmpty)
        #expect(missingA.pairChanges.coverageMessage?.contains("Run A") == true)

        let missingB = InputComparison.compare(baseline: withTrace1, candidate: noTrace2)
        #expect(missingB.pairChanges.coverage == .missingOnCandidate)
        #expect(missingB.pairChanges.propertyDiffs.isEmpty)
        #expect(missingB.pairChanges.fileDiffs.isEmpty)
        #expect(missingB.pairChanges.coverageMessage?.contains("Run B") == true)

        let missingBoth = InputComparison.compare(baseline: noTrace1, candidate: noTrace2)
        #expect(missingBoth.pairChanges.coverage == .missingOnBoth)
        #expect(missingBoth.pairChanges.propertyDiffs.isEmpty)
        #expect(missingBoth.pairChanges.fileDiffs.isEmpty)
        #expect(missingBoth.pairChanges.coverageMessage?.contains("both runs") == true)
    }

    @Test("Distinguishes user-selected A/B pair from Gradle execution history after a revert")
    func pairVsGradleExecutionHistoryOnRevert() throws {
        let root = try makeTempProject()
        defer { try? FileManager.default.removeItem(at: root) }
        let editionFile = root.appendingPathComponent("edition.txt")

        // Run 1: edition=blue
        try "blue".write(to: editionFile, atomically: true, encoding: .utf8)
        let fp1 = try InputFingerprinter.fingerprint(files: ["edition.txt"], in: root.path)
        let run1 = detail(
            record(1, duration: 1.0),
            tasks: [
                ProfileTask(path: ":checkout:render", duration: 0.4, result: .executed, reasons: ["No history is available"], changedInputs: []),
            ],
            trace: BuildTrace(properties: ["edition"], scripts: [script("build.gradle.kts", "blue")])
        )

        // Run 2: edition=green
        try "green".write(to: editionFile, atomically: true, encoding: .utf8)
        let fp2 = try InputFingerprinter.fingerprint(files: ["edition.txt"], in: root.path)
        let run2 = detail(
            record(2, duration: 1.2),
            tasks: [
                ProfileTask(path: ":checkout:render", duration: 0.45, result: .executed, reasons: ["Input changed"], changedInputs: ["edition"]),
            ],
            trace: BuildTrace(properties: ["edition"], scripts: [script("build.gradle.kts", "green")])
        )

        // Run 3: reverted to edition=blue; Gradle compares against Run 2 on disk and reports edition changed.
        try "blue".write(to: editionFile, atomically: true, encoding: .utf8)
        let fp3 = try InputFingerprinter.fingerprint(files: ["edition.txt"], in: root.path)
        let run3 = detail(
            record(3, duration: 1.1),
            tasks: [
                ProfileTask(path: ":checkout:render", duration: 0.42, result: .executed, reasons: ["Input changed"], changedInputs: ["edition"]),
            ],
            trace: BuildTrace(properties: ["edition"], scripts: [script("build.gradle.kts", "blue")])
        )

        let compare1vs3 = InputComparison.compare(
            baseline: run1,
            candidate: run3,
            baselineFingerprints: fp1,
            candidateFingerprints: fp3,
            intermediateRunCount: 1
        )
        // A/B pair shows zero property or file difference because Run 3 reverted back to Run 1.
        #expect(compare1vs3.pairChanges.coverage == .observed)
        #expect(!compare1vs3.pairChanges.hasObservedDifference)
        #expect(compare1vs3.pairChanges.changedProperties.isEmpty)
        #expect(compare1vs3.pairChanges.changedFiles.isEmpty)
        #expect(compare1vs3.pairChanges.unchangedFiles.count == 2)

        // Gradle execution history STILL reports edition changed on Run 3 relative to Run 2.
        #expect(compare1vs3.isAdjacentPair == false)
        #expect(compare1vs3.gradleExecutionHistory.intermediateRunCount == 1)
        #expect(compare1vs3.gradleExecutionHistory.hasReportedChanges)
        #expect(compare1vs3.gradleExecutionHistory.reportedInputNames == ["edition"])
        #expect(compare1vs3.gradleExecutionHistory.entries.count == 1)
        #expect(compare1vs3.gradleExecutionHistory.entries[0].path == ":checkout:render")
        #expect(compare1vs3.gradleExecutionHistory.entries[0].changedInputs == ["edition"])
        #expect(compare1vs3.historyScopeNote.contains(InputComparison.baseHistoryScopeNote))
        #expect(compare1vs3.historyScopeNote.contains("1 other recorded run"))
        #expect(compare1vs3.historyScopeNote.contains("reverted"))

        // Adjacent comparison (Run 2 vs Run 3) shows the actual file change too.
        let compare2vs3 = InputComparison.compare(
            baseline: run2,
            candidate: run3,
            baselineFingerprints: fp2,
            candidateFingerprints: fp3,
            intermediateRunCount: 0
        )
        #expect(compare2vs3.isAdjacentPair == true)
        #expect(compare2vs3.pairChanges.hasObservedDifference)
        #expect(compare2vs3.pairChanges.changedFiles.count == 2)

        // BuildComparison projection preserves the same A/B vs Gradle history distinction.
        let buildDiff = BuildComparator().compare(baseline: run1, candidate: run3)
        let projected = InputComparison(comparison: buildDiff, intermediateRunCount: 1)
        #expect(projected.pairChanges.coverage == .observed)
        #expect(!projected.pairChanges.hasObservedDifference)
        #expect(!projected.pairChanges.hasFullTraceSnapshots)
        #expect(projected.gradleExecutionHistory.reportedInputNames == ["edition"])
        #expect(projected.historyScopeNote.contains(InputComparison.baseHistoryScopeNote))
    }
}
