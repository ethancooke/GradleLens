import Foundation
import SQLite3
import Testing

@testable import GradleLensCore

@Suite("History migration and transactional persistence")
struct HistoryMigrationTests {
    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private func makeTempDir(prefix: String = "GradleLens-migration") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .resolvingSymlinksInPath()
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeSettings(_ root: URL, name: String) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try "rootProject.name = \"\(name)\"".write(
            to: root.appendingPathComponent("settings.gradle.kts"),
            atomically: true,
            encoding: .utf8
        )
    }

    private func execSQL(_ dbURL: URL, _ sql: String) throws {
        var handle: OpaquePointer?
        try #require(sqlite3_open(dbURL.path, &handle) == SQLITE_OK)
        defer { sqlite3_close(handle) }
        var error: UnsafeMutablePointer<CChar>?
        let status = sqlite3_exec(handle, sql, nil, nil, &error)
        let message = error.map { String(cString: $0) }
        if let error { sqlite3_free(error) }
        #expect(status == SQLITE_OK, "SQL failed: \(message ?? "\(status)")")
    }

    private func queryInt(_ dbURL: URL, _ sql: String) throws -> Int {
        var handle: OpaquePointer?
        try #require(sqlite3_open(dbURL.path, &handle) == SQLITE_OK)
        defer { sqlite3_close(handle) }
        var stmt: OpaquePointer?
        try #require(sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK)
        defer { sqlite3_finalize(stmt) }
        try #require(sqlite3_step(stmt) == SQLITE_ROW)
        return Int(sqlite3_column_int(stmt, 0))
    }

    private func queryString(_ dbURL: URL, _ sql: String) throws -> String? {
        var handle: OpaquePointer?
        try #require(sqlite3_open(dbURL.path, &handle) == SQLITE_OK)
        defer { sqlite3_close(handle) }
        var stmt: OpaquePointer?
        try #require(sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK)
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW,
              sqlite3_column_type(stmt, 0) != SQLITE_NULL,
              let ptr = sqlite3_column_text(stmt, 0)
        else { return nil }
        return String(cString: ptr)
    }

    private func makeReport(path: String, taskPath: String, duration: Double = 1.5, startedAt: Date) -> ProfileReport {
        ProfileReport(
            sourcePath: path,
            startedAt: startedAt,
            requestedTasks: ["assemble"],
            summary: ProfileSummary(
                totalBuildTime: duration,
                startup: 0,
                settingsAndBuildSrc: 0,
                loadingProjects: 0,
                configuringProjects: 0,
                artifactTransforms: 0,
                taskExecution: duration,
                available: []
            ),
            configuration: [],
            dependencyResolution: [],
            artifactTransforms: [],
            projectTotals: [],
            tasks: [ProfileTask(path: taskPath, duration: duration, result: .executed, startOffset: 0)],
            declaredOutcome: .succeeded
        )
    }

    private func makeAutomaticDetail(
        id: UUID,
        projectID: String,
        scanPath: String,
        startedAt: Date,
        duration: Double = 2.0,
        taskPath: String = ":app:compileKotlin",
        collectorVersion: String? = ReportContract.collectorVersion
    ) -> BuildDetail {
        var context = RunContext(basis: .span)
        context.schema = ReportContract.workSchemaVersion
        context.source = .automatic
        context.collectorVersion = collectorVersion
        context.workOutcome = .succeeded
        context.coverage = EvidenceCoverage(
            clientTiming: .missing,
            tasks: .observed,
            trace: .disabled
        )
        let record = BuildRecord(
            id: id,
            projectID: projectID,
            startedAt: startedAt,
            duration: duration,
            outcome: .succeeded,
            requestedTasks: ["assemble"],
            gradleVersion: "8.14.3",
            profilePath: nil,
            scanPath: scanPath,
            context: context
        )
        return BuildDetail(record: record, report: makeReport(path: scanPath, taskPath: taskPath, duration: duration, startedAt: startedAt))
    }

    private func makeV2JSON(id: UUID, startMs: Int64, endMs: Int64, taskPath: String = ":verifyShop") -> Data {
        Data("""
        {
          "schemaVersion": 2,
          "collectorVersion": "\(ReportContract.collectorVersion)",
          "id": "\(id.uuidString.lowercased())",
          "observedMs": \(endMs + 100),
          "outcome": "succeeded",
          "failure": null,
          "partial": false,
          "scriptFailed": false,
          "requests": ["assemble"],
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
            {
              "path": "\(taskPath)",
              "result": "executed",
              "startMs": \(startMs),
              "endMs": \(endMs),
              "incremental": false,
              "reasons": [],
              "changedInputs": []
            }
          ]
        }
        """.utf8)
    }

    @Test("Opening a v1 database twice preserves runs, converts inferred successes to unknown, and sets user_version = 2")
    func reopenV1DatabaseTwice() async throws {
        let dir = try makeTempDir(prefix: "GradleLens-v1")
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = dir.appendingPathComponent("history.sqlite")
        let succeededID = UUID()
        let failedID = UUID()

        try execSQL(db, """
            CREATE TABLE projects (
                path TEXT PRIMARY KEY,
                name TEXT,
                last_opened_at REAL,
                last_indexed_at REAL,
                source TEXT
            );
            INSERT INTO projects VALUES ('/proj', 'proj', 1, NULL, 'manual');
            CREATE TABLE builds (
                id TEXT PRIMARY KEY,
                project_id TEXT,
                started_at REAL,
                duration_seconds REAL,
                outcome TEXT,
                requested_tasks TEXT,
                gradle_version TEXT,
                profile_path TEXT UNIQUE,
                git_branch TEXT,
                git_commit TEXT,
                imported_at REAL
            );
            INSERT INTO builds VALUES (
                '\(succeededID.uuidString)', '/proj', 100, 4.2, 'succeeded', '["assemble"]',
                '8.10', '/proj/build/reports/profile/profile-1.html', 'main', NULL, 105
            );
            INSERT INTO builds VALUES (
                '\(failedID.uuidString)', '/proj', 200, 1.8, 'failed', '["test"]',
                '8.10', '/proj/build/reports/profile/profile-2.html', 'main', NULL, 205
            );
            """)
        #expect(try queryInt(db, "PRAGMA user_version;") == 0)

        var firstSnapshot: [BuildRecord] = []
        for pass in 0..<2 {
            let store = try BuildHistoryStore(databaseURL: db)
            let rows = try await store.builds(forProjectID: "/proj")
            #expect(rows.count == 2)
            #expect(try queryInt(db, "PRAGMA user_version;") == 2)
            #expect(try queryInt(db, "SELECT COUNT(*) FROM builds;") == 2)
            #expect(try queryInt(db, "SELECT COUNT(*) FROM snapshots;") == 0)

            let formerSuccess = try #require(rows.first { $0.id == succeededID })
            #expect(formerSuccess.outcome == .unknown)
            #expect(formerSuccess.context.basis == .legacy)
            #expect(!formerSuccess.eligible)

            let keptFailure = try #require(rows.first { $0.id == failedID })
            #expect(keptFailure.outcome == .failed)
            #expect(keptFailure.context.basis == .legacy)
            #expect(keptFailure.requestedTasks == ["test"])

            if pass == 0 {
                firstSnapshot = rows
            } else {
                #expect(rows == firstSnapshot)
            }
        }
    }

    @Test("Opening a pre-1.3 v2 database twice preserves runs, snapshots, and derived contract metadata")
    func reopenPre13V2DatabaseTwice() async throws {
        let dir = try makeTempDir(prefix: "GradleLens-v2-pre13")
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = dir.appendingPathComponent("history.sqlite")
        let runID = UUID()
        let scanPath = "/proj/.gradle/gradlelens/runs/scan-\(runID.uuidString.lowercased()).json"

        // Bootstrap schema at user_version = 2 first.
        _ = try BuildHistoryStore(databaseURL: db)
        let project = GradleProject(rootPath: "/proj", name: "proj", lastOpenedAt: Date(timeIntervalSince1970: 1), source: .manual)
        let bootstrap = try BuildHistoryStore(databaseURL: db)
        try await bootstrap.upsertProject(project)

        let pre13Context = #"{"basis":"Task span","exclusions":[],"directory":"","jdk":"21.0.10","flags":[],"partial":false,"workOutcome":"succeeded","failedTasks":[],"schema":2}"#
        let reportJSON = String(decoding: try JSONEncoder().encode(
            makeReport(path: scanPath, taskPath: ":app:check", duration: 3.1, startedAt: Date(timeIntervalSince1970: 500))
        ), as: UTF8.self)

        var handle: OpaquePointer?
        try #require(sqlite3_open(db.path, &handle) == SQLITE_OK)
        defer { sqlite3_close(handle) }
        var stmt: OpaquePointer?
        try #require(sqlite3_prepare_v2(handle, """
            INSERT INTO builds (id, project_id, started_at, duration_seconds, outcome, requested_tasks,
                gradle_version, profile_path, scan_path, git_branch, git_commit, imported_at, context)
            VALUES (?, ?, 500, 3.1, 'succeeded', '["assemble"]', '9.8.2', NULL, ?, 'main', NULL, 510, ?);
            """, -1, &stmt, nil) == SQLITE_OK)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, runID.uuidString, -1, Self.sqliteTransient)
        sqlite3_bind_text(stmt, 2, project.id, -1, Self.sqliteTransient)
        sqlite3_bind_text(stmt, 3, scanPath, -1, Self.sqliteTransient)
        sqlite3_bind_text(stmt, 4, pre13Context, -1, Self.sqliteTransient)
        try #require(sqlite3_step(stmt) == SQLITE_DONE)

        var snapStmt: OpaquePointer?
        try #require(sqlite3_prepare_v2(handle, "INSERT INTO snapshots (build_id, stamp, report) VALUES (?, '2/100/500', ?);", -1, &snapStmt, nil) == SQLITE_OK)
        defer { sqlite3_finalize(snapStmt) }
        sqlite3_bind_text(snapStmt, 1, runID.uuidString, -1, Self.sqliteTransient)
        sqlite3_bind_text(snapStmt, 2, reportJSON, -1, Self.sqliteTransient)
        try #require(sqlite3_step(snapStmt) == SQLITE_DONE)
        sqlite3_close(handle)
        handle = nil

        for _ in 0..<2 {
            let reopened = try BuildHistoryStore(databaseURL: db)
            let rows = try await reopened.builds(forProjectID: project.id)
            #expect(rows.count == 1)
            #expect(try queryInt(db, "PRAGMA user_version;") == 2)
            #expect(try queryInt(db, "SELECT COUNT(*) FROM snapshots;") == 1)

            let row = rows[0]
            #expect(row.id == runID)
            #expect(row.context.source == nil)
            #expect(row.context.collectorVersion == nil)
            #expect(row.context.coverage == nil)
            #expect(row.context.reportSource == .automatic)
            #expect(row.context.effectiveCoverage.clientTiming == .missing)
            #expect(row.context.effectiveCoverage.tasks == .observed)
            #expect(row.context.effectiveCoverage.trace == .disabled)

            let detail = try await reopened.detail(for: row)
            #expect(detail.report?.tasks.map(\.path) == [":app:check"])
        }
    }

    @Test("Stamp upgrade reimports live files in place while preserving deleted-source runs and snapshots")
    func stampUpgradeAndDeletedSourceRetention() async throws {
        let dir = try makeTempDir(prefix: "GradleLens-stamp")
        defer { try? FileManager.default.removeItem(at: dir) }
        let projectRoot = dir.appendingPathComponent("demo", isDirectory: true)
        let runsDir = projectRoot.appendingPathComponent(".gradle/gradlelens/runs", isDirectory: true)
        try FileManager.default.createDirectory(at: runsDir, withIntermediateDirectories: true)
        try writeSettings(projectRoot, name: "demo")

        let liveID = UUID()
        let deletedID = UUID()
        let liveURL = runsDir.appendingPathComponent("scan-\(liveID.uuidString.lowercased()).json")
        let deletedURL = runsDir.appendingPathComponent("scan-\(deletedID.uuidString.lowercased()).json")
        try makeV2JSON(id: liveID, startMs: 1_787_000_000_000, endMs: 1_787_000_002_000, taskPath: ":liveTask").write(to: liveURL)
        try makeV2JSON(id: deletedID, startMs: 1_786_999_000_000, endMs: 1_786_999_002_000, taskPath: ":deletedTask").write(to: deletedURL)

        let db = dir.appendingPathComponent("history.sqlite")
        let store = try BuildHistoryStore(databaseURL: db)
        let project = GradleProject(rootPath: projectRoot.path, name: "demo", lastOpenedAt: .now, source: .manual)
        try await store.upsertProject(project)

        let indexer = BuildIndexer()
        let (initial, _) = try await indexer.index(project: project, store: store)
        #expect(initial.imported == 2)
        #expect(initial.failed == 0)

        // Simulate older index stamp prefix on both rows and remove one source file from disk.
        let oldPrefix = "\(ReportContract.indexStampVersion - 1)/"
        try execSQL(db, "UPDATE snapshots SET stamp = '\(oldPrefix)' || substr(stamp, instr(stamp, '/') + 1);")
        try FileManager.default.removeItem(at: deletedURL)

        let (reindexed, _) = try await indexer.index(project: project, store: store)
        #expect(reindexed.imported == 1)
        #expect(reindexed.skippedExisting == 0)
        #expect(reindexed.failed == 0)

        let rows = try await store.builds(forProjectID: project.id)
        #expect(rows.count == 2)
        #expect(try queryInt(db, "SELECT COUNT(*) FROM snapshots;") == 2)

        let liveStamp = try queryString(db, "SELECT stamp FROM snapshots WHERE build_id = '\(liveID.uuidString)';")
        let deletedStamp = try queryString(db, "SELECT stamp FROM snapshots WHERE build_id = '\(deletedID.uuidString)';")
        #expect(liveStamp?.hasPrefix("\(ReportContract.indexStampVersion)/") == true)
        #expect(deletedStamp?.hasPrefix(oldPrefix) == true)

        let keptDeleted = try #require(rows.first { $0.id == deletedID })
        #expect(try await store.detail(for: keptDeleted).report?.tasks.map(\.path) == [":deletedTask"])

        let (secondPass, _) = try await indexer.index(project: project, store: store)
        #expect(secondPass.imported == 0)
        #expect(secondPass.skippedExisting == 1)
        #expect(secondPass.failed == 0)
    }

    @Test("Moved or aliased run ID updates in place within same project, rejects cross-project and path reuse conflicts")
    func duplicateIDAndMovedPathHandling() async throws {
        let dir = try makeTempDir(prefix: "GradleLens-id")
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = dir.appendingPathComponent("history.sqlite")
        let store = try BuildHistoryStore(databaseURL: db)

        let projectA = GradleProject(rootPath: "/projA", name: "projA", lastOpenedAt: .now, source: .manual)
        let projectB = GradleProject(rootPath: "/projB", name: "projB", lastOpenedAt: .now, source: .manual)
        try await store.upsertProject(projectA)
        try await store.upsertProject(projectB)

        let runID = UUID()
        let originalPath = "/projA/.gradle/gradlelens/runs/scan-original.json"
        let movedPath = "/projA/.gradle/gradlelens/runs/scan-moved.json"
        let original = makeAutomaticDetail(
            id: runID,
            projectID: projectA.id,
            scanPath: originalPath,
            startedAt: Date(timeIntervalSince1970: 1000),
            duration: 2.0,
            taskPath: ":old"
        )
        try await store.save(original, stamp: "3/100/1000")

        // Same UUID from a moved/aliased path in the SAME project updates in place.
        let moved = makeAutomaticDetail(
            id: runID,
            projectID: projectA.id,
            scanPath: movedPath,
            startedAt: Date(timeIntervalSince1970: 1000),
            duration: 2.5,
            taskPath: ":updated"
        )
        try await store.save(moved, stamp: "3/120/1001")

        let afterMove = try await store.builds(forProjectID: projectA.id)
        #expect(afterMove.count == 1)
        #expect(afterMove[0].id == runID)
        #expect(afterMove[0].scanPath == movedPath)
        #expect(afterMove[0].duration == 2.5)
        #expect(try queryInt(db, "SELECT COUNT(*) FROM snapshots;") == 1)
        #expect(try await store.detail(for: afterMove[0]).report?.tasks.map(\.path) == [":updated"])

        // Same UUID from a DIFFERENT project rejects cleanly and leaves row untouched.
        let crossProject = makeAutomaticDetail(
            id: runID,
            projectID: projectB.id,
            scanPath: "/projB/.gradle/gradlelens/runs/scan-copy.json",
            startedAt: Date(timeIntervalSince1970: 1000),
            duration: 9.0,
            taskPath: ":tampered"
        )
        do {
            try await store.save(crossProject, stamp: "3/200/1002")
            Issue.record("Expected cross-project conflict error")
        } catch let error as GradleLensError {
            #expect(error.localizedDescription.contains("Evidence already belongs to another project."))
        }
        #expect(try await store.builds(forProjectID: projectB.id).isEmpty)
        #expect(try await store.builds(forProjectID: projectA.id)[0].scanPath == movedPath)

        // Different UUID reusing an existing scan_path rejects cleanly and rolls back both builds and snapshots.
        let reusedPath = makeAutomaticDetail(
            id: UUID(),
            projectID: projectA.id,
            scanPath: movedPath,
            startedAt: Date(timeIntervalSince1970: 1100),
            duration: 4.0,
            taskPath: ":conflict"
        )
        do {
            try await store.save(reusedPath, stamp: "3/300/1003")
            Issue.record("Expected reused path conflict error")
        } catch let error as GradleLensError {
            #expect(error.localizedDescription.contains("Capture path reused with a different run ID."))
        }

        let afterConflict = try await store.builds(forProjectID: projectA.id)
        #expect(afterConflict.count == 1)
        #expect(afterConflict[0].id == runID)
        #expect(afterConflict[0].duration == 2.5)
        #expect(try queryInt(db, "SELECT COUNT(*) FROM snapshots;") == 1)
        #expect(try await store.detail(for: afterConflict[0]).report?.tasks.map(\.path) == [":updated"])
    }

    @Test("save rolls back both builds and snapshots when snapshot insertion fails mid-transaction")
    func transactionRollbackOnSnapshotFailure() async throws {
        let dir = try makeTempDir(prefix: "GradleLens-rollback")
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = dir.appendingPathComponent("history.sqlite")
        let store = try BuildHistoryStore(databaseURL: db)
        let project = GradleProject(rootPath: "/proj", name: "proj", lastOpenedAt: .now, source: .manual)
        try await store.upsertProject(project)

        let existingID = UUID()
        let existingPath = "/proj/.gradle/gradlelens/runs/scan-existing.json"
        try await store.save(
            makeAutomaticDetail(
                id: existingID,
                projectID: project.id,
                scanPath: existingPath,
                startedAt: Date(timeIntervalSince1970: 100),
                duration: 1.5,
                taskPath: ":original"
            ),
            stamp: "3/100/100"
        )

        // Inject a failure during snapshot insert/replace.
        try execSQL(db, """
            CREATE TRIGGER fail_snapshot_insert
            BEFORE INSERT ON snapshots
            BEGIN
                SELECT RAISE(ABORT, 'injected');
            END;
            """)

        // 1. Inserting a brand-new build must leave neither builds nor snapshots containing it.
        let newID = UUID()
        await #expect(throws: GradleLensError.self) {
            try await store.save(
                makeAutomaticDetail(
                    id: newID,
                    projectID: project.id,
                    scanPath: "/proj/.gradle/gradlelens/runs/scan-new.json",
                    startedAt: Date(timeIntervalSince1970: 200),
                    duration: 5.0,
                    taskPath: ":new"
                ),
                stamp: "3/200/200"
            )
        }
        #expect(try await store.build(id: newID) == nil)
        #expect(try queryInt(db, "SELECT COUNT(*) FROM builds;") == 1)
        #expect(try queryInt(db, "SELECT COUNT(*) FROM snapshots;") == 1)

        // 2. Updating an existing build must roll back the builds row mutation too.
        await #expect(throws: GradleLensError.self) {
            try await store.save(
                makeAutomaticDetail(
                    id: existingID,
                    projectID: project.id,
                    scanPath: existingPath,
                    startedAt: Date(timeIntervalSince1970: 100),
                    duration: 99.0,
                    taskPath: ":mutated"
                ),
                stamp: "3/999/999"
            )
        }
        let untouched = try #require(await store.build(id: existingID))
        #expect(untouched.duration == 1.5)
        #expect(try await store.detail(for: untouched).report?.tasks.map(\.path) == [":original"])
        #expect(try queryString(db, "SELECT stamp FROM snapshots WHERE build_id = '\(existingID.uuidString)';") == "3/100/100")
    }

    @Test("Reindexing after source cleanup preserves detail(for:) and taskHistory(_:run:)")
    func sourceCleanupPreservesDetailAndTaskHistory() async throws {
        let dir = try makeTempDir(prefix: "GradleLens-cleanup")
        defer { try? FileManager.default.removeItem(at: dir) }
        let projectRoot = dir.appendingPathComponent("cleanup", isDirectory: true)
        let runsDir = projectRoot.appendingPathComponent(".gradle/gradlelens/runs", isDirectory: true)
        try FileManager.default.createDirectory(at: runsDir, withIntermediateDirectories: true)
        try writeSettings(projectRoot, name: "cleanup")

        let firstID = UUID()
        let secondID = UUID()
        try makeV2JSON(id: firstID, startMs: 1_787_000_000_000, endMs: 1_787_000_001_500, taskPath: ":app:compile")
            .write(to: runsDir.appendingPathComponent("scan-first.json"))
        try makeV2JSON(id: secondID, startMs: 1_787_000_010_000, endMs: 1_787_000_012_200, taskPath: ":app:compile")
            .write(to: runsDir.appendingPathComponent("scan-second.json"))

        let db = dir.appendingPathComponent("history.sqlite")
        let store = try BuildHistoryStore(databaseURL: db)
        let project = GradleProject(rootPath: projectRoot.path, name: "cleanup", lastOpenedAt: .now, source: .manual)
        try await store.upsertProject(project)

        let indexer = BuildIndexer()
        let (initial, _) = try await indexer.index(project: project, store: store)
        #expect(initial.imported == 2)
        #expect(initial.failed == 0)

        // Delete the entire runs directory (simulating clean/source cleanup).
        try FileManager.default.removeItem(at: runsDir)

        let (afterCleanup, _) = try await indexer.index(project: project, store: store)
        #expect(afterCleanup.imported == 0)
        #expect(afterCleanup.skippedExisting == 0)
        #expect(afterCleanup.failed == 0)

        let runs = try await store.builds(forProjectID: project.id)
        #expect(runs.count == 2)
        for run in runs {
            let detail = try await store.detail(for: run)
            #expect(detail.report?.tasks.map(\.path) == [":app:compile"])
        }
        let history = try await store.taskHistory(":app:compile", run: runs[0])
        #expect(history.count == 2)
        #expect(Set(history.map(\.id)) == Set([firstID, secondID]))
    }

    @Test("Rejects future SQLite user_version without modifying stored rows")
    func rejectsFutureSQLiteVersion() async throws {
        let dir = try makeTempDir(prefix: "GradleLens-future")
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = dir.appendingPathComponent("history.sqlite")
        _ = try BuildHistoryStore(databaseURL: db)
        try execSQL(db, "PRAGMA user_version = 99;")

        do {
            _ = try BuildHistoryStore(databaseURL: db)
            Issue.record("Expected unsupported history version error")
        } catch let error as GradleLensError {
            #expect(error.localizedDescription.contains("Unsupported history version"))
        }
        #expect(try queryInt(db, "PRAGMA user_version;") == 99)
    }
}
