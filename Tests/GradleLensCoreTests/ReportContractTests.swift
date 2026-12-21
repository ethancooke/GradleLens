import Foundation
import SQLite3
import Testing
@testable import GradleLensCore

@Suite("Report contract")
struct ReportContractTests {
    @Test("Decodes today's unversioned-collector schema v2 fixture")
    func decodesSchemaV2Fixture() throws {
        let url = try fixtureURL("sample-scan-v2", extension: "json")
        let data = try Data(contentsOf: url)
        let detail = try EventParser().parse(data, path: url.path, project: "/tmp/shop")
        let row = detail.record
        let report = try #require(detail.report)

        #expect(row.id == UUID(uuidString: "11111111-2222-4333-8444-555555555555"))
        #expect(row.context.schema == ReportContract.workSchemaVersion)
        #expect(row.context.source == .automatic)
        #expect(row.context.reportSource == .automatic)
        #expect(row.context.collectorVersion == nil)
        #expect(row.context.basis == .span)
        #expect(row.outcome == .succeeded)
        #expect(row.context.workOutcome == .succeeded)
        #expect(row.context.exitCode == nil)
        #expect(!row.context.partial)
        #expect(row.startedAt == Date(timeIntervalSince1970: 1_787_000_001.0))
        #expect(abs(row.duration - 3.2) < 0.000_1)
        #expect(row.gradleVersion == "9.8.2")
        #expect(row.context.jdk == "21.0.10")
        #expect(row.gitBranch == "main")
        #expect(row.gitCommit == "0123456789abcdef0123456789abcdef01234567")

        #expect(report.tasks.count == 3)
        #expect(report.tasks[0].result == .fromCache)
        #expect(abs(report.tasks[0].duration - 0.45) < 0.000_1)
        #expect(report.tasks[0].startOffset == 0)
        #expect(report.tasks[1].result == .executed)
        #expect(report.tasks[1].changedInputs == ["edition"])
        #expect(report.tasks[1].reasons == ["Input changed"])
        #expect(abs((report.tasks[1].startOffset ?? -1) - 0.5) < 0.000_1)
        #expect(report.trace == nil)

        let coverage = try #require(row.context.coverage)
        #expect(coverage.clientTiming == .missing)
        #expect(coverage.tasks == .observed)
        #expect(coverage.trace == .disabled)
        #expect(coverage.configuration == .missing)
        #expect(coverage.tests == .missing)
        #expect(coverage.dependencies == .missing)
    }

    @Test("Decodes schema v3 launcher fixture and allows independent collector releases")
    func decodesSchemaV3AndIndependentCollectorVersion() throws {
        let url = try fixtureURL("sample-scan-v3", extension: "json")
        let data = try Data(contentsOf: url)
        let detail = try EventParser().parse(data, path: url.path, project: "/tmp/shop")
        let row = detail.record
        let report = try #require(detail.report)

        #expect(row.id == UUID(uuidString: "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"))
        #expect(row.context.schema == ReportContract.clientSchemaVersion)
        #expect(row.context.source == .launcher)
        #expect(row.context.reportSource == .launcher)
        #expect(row.context.collectorVersion == "0.2.0")
        #expect(row.context.basis == .client)
        #expect(row.context.exitCode == 0)
        #expect(row.context.workers == 3)
        #expect(row.context.directory == "checkout")
        #expect(row.context.exclusions == [":catalog:lint"])
        #expect(row.startedAt == Date(timeIntervalSince1970: 1_787_000_000.0))
        #expect(abs(row.duration - 12.0) < 0.000_1)
        #expect(abs((report.tasks[0].startOffset ?? -1) - 2.0) < 0.000_1)
        #expect(report.trace?.properties == ["edition"])
        #expect(report.trace?.scripts.count == 1)

        let coverage = try #require(row.context.coverage)
        #expect(coverage.clientTiming == .observed)
        #expect(coverage.tasks == .observed)
        #expect(coverage.trace == .observed)
        #expect(coverage.configuration == .missing)
        #expect(coverage.tests == .missing)
        #expect(coverage.dependencies == .missing)

        let bumped = try #require(String(data: data, encoding: .utf8))
            .replacingOccurrences(of: "\"collectorVersion\": \"0.2.0\"", with: "\"collectorVersion\": \"0.9.0-beta.1\"")
        let nextCollector = try EventParser().parse(Data(bumped.utf8), path: url.path, project: "/tmp/shop")
        #expect(nextCollector.record.context.schema == ReportContract.clientSchemaVersion)
        #expect(nextCollector.record.context.collectorVersion == "0.9.0-beta.1")

        for badVersion in ["", "invalid", "1.0.0\ninjected", String(repeating: "1", count: 33)] {
            let tampered = try #require(String(data: data, encoding: .utf8))
                .replacingOccurrences(of: "\"collectorVersion\": \"0.2.0\"", with: "\"collectorVersion\": \"\(badVersion.replacingOccurrences(of: "\n", with: "\\n"))\"")
            #expect(throws: GradleLensError.self) {
                try EventParser().parse(Data(tampered.utf8), path: url.path, project: "/tmp/shop")
            }
        }
    }

    @Test("Distinguishes missing, disabled, partial, observed empty and observed states")
    func evidenceStates() throws {
        let parser = EventParser()

        func v2JSON(
            outcome: String = "succeeded",
            partial: Bool = false,
            tasks: String = "[]",
            properties: String = "null",
            scripts: String = "null",
            flags: String = "[]"
        ) -> String {
            """
            {
              "schemaVersion": 2,
              "collectorVersion": "0.2.0",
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
              "flags": \(flags),
              "branch": null,
              "commit": null,
              "projectProperties": \(properties),
              "scripts": \(scripts),
              "tasks": \(tasks)
            }
            """
        }

        func v3JSON(
            exitCode: Int = 0,
            clientFlags: String = "[]",
            events: String
        ) -> Data {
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

        // 1. Automatic failed before tasks -> tasks observed empty, clientTiming missing, trace disabled.
        let autoFailedEmpty = try parser.parse(Data(v2JSON(outcome: "failed").utf8), path: "a.json", project: "p")
        #expect(autoFailedEmpty.record.context.basis == .unavailable)
        #expect(!autoFailedEmpty.record.context.partial)
        #expect(autoFailedEmpty.record.context.coverage?.clientTiming == .missing)
        #expect(autoFailedEmpty.record.context.coverage?.tasks == .empty)
        #expect(autoFailedEmpty.record.context.coverage?.trace == .disabled)

        // 2. Automatic succeeded with zero tasks -> partial (suspicious missing task events).
        let autoSucceededEmpty = try parser.parse(Data(v2JSON(outcome: "succeeded").utf8), path: "b.json", project: "p")
        #expect(autoSucceededEmpty.record.context.partial)
        #expect(autoSucceededEmpty.record.context.coverage?.tasks == .partial)

        // 3. Launcher dry-run with zero tasks -> tasks observed empty, not partial, still ineligible.
        let dryRun = try parser.parse(v3JSON(clientFlags: "[\"dry run\"]", events: v2JSON(outcome: "succeeded")), path: "c.json", project: "p")
        #expect(!dryRun.record.context.partial)
        #expect(!dryRun.record.eligible)
        #expect(dryRun.record.context.coverage?.clientTiming == .observed)
        #expect(dryRun.record.context.coverage?.tasks == .empty)
        #expect(dryRun.record.context.coverage?.trace == .disabled)

        // 4. Launcher with --explain enabled and zero properties + zero scripts -> trace observed empty.
        let emptyTrace = try parser.parse(
            v3JSON(events: v2JSON(tasks: oneTask, properties: "[]", scripts: "[]")),
            path: "d.json",
            project: "p"
        )
        #expect(emptyTrace.report?.trace != nil)
        #expect(emptyTrace.report?.trace?.properties.isEmpty == true)
        #expect(emptyTrace.report?.trace?.scripts.isEmpty == true)
        #expect(emptyTrace.record.context.coverage?.trace == .empty)

        // 5. Launcher with --explain properties present but missing scripts -> trace partial.
        let partialTrace = try parser.parse(
            v3JSON(events: v2JSON(tasks: oneTask, properties: "[\"edition\"]", scripts: "null")),
            path: "e.json",
            project: "p"
        )
        #expect(partialTrace.report?.trace == nil)
        #expect(partialTrace.record.context.coverage?.trace == .partial)

        // 6. Launcher with listener exception -> tasks partial.
        let listenerError = try parser.parse(
            v3JSON(events: v2JSON(partial: true, tasks: oneTask)),
            path: "f.json",
            project: "p"
        )
        #expect(listenerError.record.context.partial)
        #expect(listenerError.record.context.coverage?.tasks == .partial)

        // 7. Launcher where work succeeded but client exited non-zero -> clientTiming partial.
        let conflict = try parser.parse(
            v3JSON(exitCode: 1, events: v2JSON(outcome: "succeeded", tasks: oneTask)),
            path: "g.json",
            project: "p"
        )
        #expect(conflict.record.outcome == .failed)
        #expect(conflict.record.context.partial)
        #expect(conflict.record.context.coverage?.clientTiming == .partial)
        #expect(conflict.record.context.coverage?.tasks == .observed)

        // 8. Legacy schema v1 keeps legacy source and missing client/trace coverage.
        let v1URL = try fixtureURL("sample-scan", extension: "json")
        let legacy = try parser.parse(Data(contentsOf: v1URL), path: v1URL.path, project: "p")
        #expect(legacy.record.context.source == .legacyScan)
        #expect(legacy.record.context.basis == .legacy)
        #expect(legacy.record.context.coverage?.clientTiming == .missing)
        #expect(legacy.record.context.coverage?.tasks == .observed)
        #expect(legacy.record.context.coverage?.trace == .missing)
    }

    @Test("Rejects unsupported schema versions visibly during parsing and indexing")
    func rejectsUnsupportedVersionsVisibly() async throws {
        let parser = EventParser()
        let v4URL = try fixtureURL("sample-scan-unsupported-v4", extension: "json")
        let v4Data = try Data(contentsOf: v4URL)

        for (payload, expectedFragment) in [
            (v4Data, "Unsupported capture schema 4"),
            (Data(#"{"schemaVersion":0}"#.utf8), "Unsupported capture schema 0"),
            (Data(#"{"schemaVersion":99}"#.utf8), "Unsupported capture schema 99"),
            (Data(#"{"id":"missing-version"}"#.utf8), "Missing or invalid capture schema version"),
            (Data(#"{"schemaVersion":"2"}"#.utf8), "Missing or invalid capture schema version"),
            (
                Data(#"{"schemaVersion":3,"startMs":1,"endMs":2,"exitCode":0,"rerun":false,"events":{"schemaVersion":4}}"#.utf8),
                "Unsupported nested capture schema 4"
            ),
        ] {
            do {
                _ = try parser.parse(payload, path: "scan.json", project: "p")
                Issue.record("Expected unsupported schema error containing \(expectedFragment)")
            } catch let error as GradleLensError {
                #expect(error.localizedDescription.contains(expectedFragment), "Got: \(error.localizedDescription)")
            }
        }

        // End-to-end indexing: valid v2 imports while unsupported v4 surfaces in issues and CaptureHealth.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("GradleLens-contract-\(UUID().uuidString)")
        let runsDir = root.appendingPathComponent(".gradle/gradlelens/runs", isDirectory: true)
        try FileManager.default.createDirectory(at: runsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try "rootProject.name = \"contract-demo\"".write(
            to: root.appendingPathComponent("settings.gradle.kts"),
            atomically: true,
            encoding: .utf8
        )
        let v2Data = try Data(contentsOf: fixtureURL("sample-scan-v2", extension: "json"))
        try v2Data.write(to: runsDir.appendingPathComponent("scan-valid-v2.json"))
        try v4Data.write(to: runsDir.appendingPathComponent("scan-future-v4.json"))

        let store = try BuildHistoryStore.inMemory()
        let project = GradleProject(rootPath: root.path, name: "contract-demo", lastOpenedAt: .now, source: .manual)
        try await store.upsertProject(project)
        let (result, _) = try await BuildIndexer().index(project: project, store: store)
        #expect(result.imported == 1)
        #expect(result.failed == 1)
        #expect(result.issues.count == 1)
        #expect(result.issues[0].contains("scan-future-v4.json"))
        #expect(result.issues[0].contains("Unsupported capture schema 4"))

        let builds = try await store.builds(forProjectID: project.id)
        #expect(builds.count == 1)
        #expect(builds[0].id == UUID(uuidString: "11111111-2222-4333-8444-555555555555"))

        let health = CaptureHealth(
            history: builds,
            status: nil,
            included: true,
            wrapper: nil,
            missing: false,
            review: false,
            issues: result.issues
        )
        #expect(health.needsAttention)
        #expect(health.issues == result.issues)
        #expect(health.lastTaskReport?.id == builds[0].id)
    }

    @Test("Preserves older SQLite history without duplicates and upgrades retained files on stamp bump")
    func preservesOlderHistoryAcrossReopenAndReimport() async throws {
        let dir = FileManager.default.temporaryDirectory
            .resolvingSymlinksInPath()
            .appendingPathComponent("GradleLens-hist-\(UUID().uuidString)")
        let projectRoot = dir.appendingPathComponent("shop", isDirectory: true)
        let runsDir = projectRoot.appendingPathComponent(".gradle/gradlelens/runs", isDirectory: true)
        try FileManager.default.createDirectory(at: runsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        try "rootProject.name = \"shop\"".write(
            to: projectRoot.appendingPathComponent("settings.gradle.kts"),
            atomically: true,
            encoding: .utf8
        )
        let liveFile = runsDir.appendingPathComponent("scan-live.json")
        let v2Data = try Data(contentsOf: fixtureURL("sample-scan-v2", extension: "json"))
        try v2Data.write(to: liveFile)
        let indexedLiveFile = try #require(
            try FileManager.default.contentsOfDirectory(at: runsDir, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]).first
        )
        let liveID = UUID(uuidString: "11111111-2222-4333-8444-555555555555")!
        let deletedID = UUID(uuidString: "22222222-3333-4444-8555-666666666666")!
        let deletedPath = indexedLiveFile.deletingLastPathComponent().appendingPathComponent("scan-deleted.json").path

        let db = dir.appendingPathComponent("history.sqlite")
        let initialStore = try BuildHistoryStore(databaseURL: db)
        let project = GradleProject(rootPath: projectRoot.path, name: "shop", lastOpenedAt: .now, source: .manual)
        try await initialStore.upsertProject(project)

        // Seed pre-1.3 RunContext JSON (no source, collectorVersion or coverage) and old stamp prefix "2/".
        let legacyContextJSON = """
        {"basis":"Task span","exclusions":[],"directory":"","jdk":"21.0.10","flags":["configuration cache"],"partial":false,"workOutcome":"succeeded","failedTasks":[],"schema":2}
        """
        let snapshotReport = ProfileReport(
            sourcePath: deletedPath,
            startedAt: Date(timeIntervalSince1970: 1_786_999_000),
            requestedTasks: ["verifyShop"],
            summary: ProfileSummary(
                totalBuildTime: 2.0,
                startup: 0,
                settingsAndBuildSrc: 0,
                loadingProjects: 0,
                configuringProjects: 0,
                artifactTransforms: 0,
                taskExecution: 0,
                available: []
            ),
            configuration: [],
            dependencyResolution: [],
            artifactTransforms: [],
            projectTotals: [],
            tasks: [ProfileTask(path: ":verifyShop", duration: 2.0, result: .executed, startOffset: 0)],
            declaredOutcome: .succeeded
        )
        let snapshotJSON = String(decoding: try JSONEncoder().encode(snapshotReport), as: UTF8.self)
        let liveInfo = try indexedLiveFile.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let oldStamp = "2/\(liveInfo.fileSize ?? 0)/\(liveInfo.contentModificationDate?.timeIntervalSince1970 ?? 0)"

        var handle: OpaquePointer?
        try #require(sqlite3_open(db.path, &handle) == SQLITE_OK)
        defer { sqlite3_close(handle) }
        func insertRow(id: UUID, startedAt: Double, scanPath: String, stamp: String) throws {
            var stmt: OpaquePointer?
            let sql = """
            INSERT INTO builds (id, project_id, started_at, duration_seconds, outcome, requested_tasks,
                gradle_version, profile_path, scan_path, git_branch, git_commit, imported_at, context)
            VALUES (?, ?, ?, 2.0, 'succeeded', '["verifyShop"]', '9.8.2', NULL, ?, 'main', NULL, 100, ?);
            """
            try #require(sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK)
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, id.uuidString, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            sqlite3_bind_text(stmt, 2, project.id, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            sqlite3_bind_double(stmt, 3, startedAt)
            sqlite3_bind_text(stmt, 4, scanPath, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            sqlite3_bind_text(stmt, 5, legacyContextJSON, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            try #require(sqlite3_step(stmt) == SQLITE_DONE)

            var snapStmt: OpaquePointer?
            let snapSQL = "INSERT INTO snapshots (build_id, stamp, report) VALUES (?, ?, ?);"
            try #require(sqlite3_prepare_v2(handle, snapSQL, -1, &snapStmt, nil) == SQLITE_OK)
            defer { sqlite3_finalize(snapStmt) }
            sqlite3_bind_text(snapStmt, 1, id.uuidString, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            sqlite3_bind_text(snapStmt, 2, stamp, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            sqlite3_bind_text(snapStmt, 3, snapshotJSON, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            try #require(sqlite3_step(snapStmt) == SQLITE_DONE)
        }
        try insertRow(id: deletedID, startedAt: 1_786_999_000, scanPath: deletedPath, stamp: "2/100/100")
        try insertRow(id: liveID, startedAt: 1_787_000_001, scanPath: indexedLiveFile.path, stamp: oldStamp)
        sqlite3_close(handle)
        handle = nil

        // Opening older database twice preserves both rows without duplicates and infers contract metadata.
        for _ in 0..<2 {
            let reopened = try BuildHistoryStore(databaseURL: db)
            let rows = try await reopened.builds(forProjectID: project.id)
            #expect(rows.count == 2)
            let preserved = try #require(rows.first { $0.id == deletedID })
            #expect(preserved.context.source == nil)
            #expect(preserved.context.reportSource == .automatic)
            #expect(preserved.context.effectiveCoverage.clientTiming == .missing)
            #expect(preserved.context.effectiveCoverage.tasks == .observed)
            #expect(preserved.context.effectiveCoverage.trace == .disabled)
            let detail = try await reopened.detail(for: preserved)
            #expect(detail.report?.tasks.map(\.path) == [":verifyShop"])
        }

        // Indexing re-normalizes the live file in place under stamp v3 while keeping deleted-source history intact.
        let store = try BuildHistoryStore(databaseURL: db)
        let (firstPass, _) = try await BuildIndexer().index(project: project, store: store)
        #expect(firstPass.issues.isEmpty, "\(firstPass.issues)")
        #expect(firstPass.imported == 1)
        #expect(firstPass.failed == 0)

        let afterIndex = try await store.builds(forProjectID: project.id)
        #expect(afterIndex.count == 2)
        let upgraded = try #require(afterIndex.first { $0.id == liveID })
        #expect(upgraded.context.source == .automatic)
        #expect(upgraded.context.coverage?.tasks == .observed)
        let keptDeleted = try #require(afterIndex.first { $0.id == deletedID })
        #expect(try await store.detail(for: keptDeleted).report?.tasks.count == 1)

        // Second index pass skips unchanged stamp v3 file.
        let (secondPass, _) = try await BuildIndexer().index(project: project, store: store)
        #expect(secondPass.imported == 0)
        #expect(secondPass.skippedExisting == 1)
        #expect(secondPass.failed == 0)
    }

    @Test("Bundled bootstrap and collector JAR are present and match contract packaging")
    func bundledCollectorVersion() {
        let script = CaptureScriptInstaller.bundledScript()
        #expect(script.contains("com.gradlelens.collector.GradleLensPlugin"))
        #expect(script.contains("gradlelens-collector.jar"))
        let jar = CaptureScriptInstaller.bundledCollectorJar()
        #expect(CaptureScriptInstaller.looksLikeCollectorJar(jar))
    }
}
