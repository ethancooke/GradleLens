import Foundation
import SQLite3
import Testing
@testable import GradleLensCore

@Suite("Evidence boundaries")
struct EvidenceTests {
    @Test func taskOverlap() {
        let tasks = [("a", 1.0, 3.0), ("b", 2, 1), ("c", 6, 2)].map {
            ProfileTask(path: $0.0, duration: $0.2, result: .executed, startOffset: $0.1)
        }
        let metrics = TaskTiming(tasks)
        #expect(metrics.work == 6 && metrics.busy == 5 && metrics.span == 7)
        #expect(DurationFormat.signed(-0.21) == "−210ms")
    }

    @Test func missingDetail() throws {
        let row = BuildRecord(projectID: "a", startedAt: .now, duration: 1, outcome: .succeeded, requestedTasks: ["assemble"])
        let report = try ProfileReportParser().parse(fileAt: fixtureURL("sample-profile", extension: "html"))
        let comparison = BuildComparator().compare(baseline: .init(record: row, report: nil), candidate: .init(record: row, report: report))
        #expect(!comparison.hasTaskEvidence && comparison.appeared.isEmpty && comparison.disappeared.isEmpty)
    }

    @Test func baseline() {
        func run(_ n: Int, _ result: BuildOutcome = .succeeded, _ exclude: Bool = false) -> BuildRecord {
            var context = RunContext()
            if exclude { context.exclusions = ["test"] }
            return BuildRecord(projectID: "a", startedAt: Date(timeIntervalSince1970: Double(n)), duration: Double(n),
                               outcome: result, requestedTasks: ["build"], context: context)
        }
        let prior = (1...5).map { run($0) }
        let last = run(10)
        let all = prior + [run(6, .failed), run(7, .unknown), run(8, .succeeded, true), last]
        #expect(last.previous(in: all)?.id == prior.last?.id)
        let snapshot = TrendAnalyzer().snapshot(in: all, commandKey: "build", range: .init(preset: .all), branch: nil)
        #expect(snapshot.stats.included == 6)
        #expect(snapshot.stats.latestVsMedian == 7)
        #expect(snapshot.stats.p95Duration == nil)
        #expect(snapshot.stats.failureRate == 1.0 / 7)
    }

    @Test func invalidEvidence() throws {
        let parser = EventParser()
        #expect(throws: GradleLensError.self) {
            try parser.parse(Data(#"{"schemaVersion":99}"#.utf8), path: "scan.json", project: "x")
        }
        let row = "<tr><td>Total Build Time</td><td>1s</td></tr>"
        #expect(throws: GradleLensError.self) {
            try ProfileReportParser().parse(html: "<h2>Summary</h2><table>\(row)\(row)</table>", sourcePath: "x")
        }
    }

    @Test func supplementaryEvidence() throws {
        let input = "secret=TOKEN\n> Task :test FAILED\nBUILD FAILED in 1s\n"
        let evidence = try SupportingEvidenceReader.log(input)
        #expect(evidence.lines.count == 2)
        #expect(!evidence.lines.joined().contains("TOKEN"))
        #expect(throws: GradleLensError.self) { try SupportingEvidenceReader.log(input + input) }
        let xml = #"<testsuite><testcase name="a"><failure>private</failure></testcase><testcase name="b"/></testsuite>"#
        #expect(try SupportingEvidenceReader.junit(xml).lines == ["a"])
        #expect(throws: GradleLensError.self) { try SupportingEvidenceReader.junit("<!DOCTYPE testsuite>" + xml) }
    }

    @Test func preservesModifiedHelper() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let installer = CaptureScriptInstaller(homeDirectory: dir, environment: [:])
        try installer.install()
        let url = installer.installURL()
        try installer.reinstall()
        #expect(installer.status().matchesBundled)
        #expect(!installer.status().legacy)
        try "different".write(to: url, atomically: true, encoding: .utf8)
        #expect(throws: GradleLensError.self) { try installer.reinstall() }
        #expect(throws: (any Error).self) { try installer.install() }
        #expect(throws: GradleLensError.self) { try installer.uninstall() }
        #expect(try String(contentsOf: url, encoding: .utf8) == "different")
    }

    @Test func refusesLinkedHelper() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let installer = CaptureScriptInstaller(homeDirectory: dir, environment: [:])
        try installer.install()
        let target = dir.appendingPathComponent("original")
        try FileManager.default.moveItem(at: installer.installURL(), to: target)
        try FileManager.default.createSymbolicLink(at: installer.installURL(), withDestinationURL: target)
        #expect(!installer.status().matchesBundled)
        #expect(throws: GradleLensError.self) { try installer.reinstall() }
        #expect(throws: GradleLensError.self) { try installer.uninstall() }
        #expect(try String(contentsOf: target, encoding: .utf8) == CaptureScriptInstaller.bundledScript())
    }

    @Test func migratesExistingHistory() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = dir.appendingPathComponent("history.sqlite")
        let id = UUID()
        var handle: OpaquePointer?
        try #require(sqlite3_open(db.path, &handle) == SQLITE_OK)
        let schema = """
            CREATE TABLE projects (path TEXT PRIMARY KEY, name TEXT, last_opened_at REAL, last_indexed_at REAL, source TEXT);
            INSERT INTO projects VALUES ('/project', 'project', 1, NULL, 'manual');
            CREATE TABLE builds (id TEXT PRIMARY KEY, project_id TEXT, started_at REAL, duration_seconds REAL,
                outcome TEXT, requested_tasks TEXT, gradle_version TEXT, profile_path TEXT UNIQUE,
                git_branch TEXT, git_commit TEXT, imported_at REAL);
            INSERT INTO builds VALUES ('\(id.uuidString)', '/project', 10, 2, 'succeeded', '["test"]', NULL,
                '/project/old.html', NULL, NULL, 12);
            """
        let status = sqlite3_exec(handle, schema, nil, nil, nil)
        sqlite3_close(handle)
        try #require(status == SQLITE_OK)
        let store = try BuildHistoryStore(databaseURL: db)
        let migrated = try await store.build(id: id)
        let row = try #require(migrated)
        #expect(row.outcome == .unknown && row.context.basis == .legacy && !row.eligible)
        #expect(row.requestedTasks == ["test"])
        let detail = try await store.detail(for: row)
        #expect(detail.report == nil)
        let reopened = try BuildHistoryStore(databaseURL: db)
        let read = try await reopened.build(id: id)
        #expect(read == row)
    }

    @Test func largeHistory() async throws {
        let store = try BuildHistoryStore.inMemory()
        let project = GradleProject(rootPath: "/tmp/history", name: "history", lastOpenedAt: .now, source: .manual)
        try await store.upsertProject(project)
        for n in 0...2000 {
            try await store.upsertBuild(BuildRecord(projectID: project.id, startedAt: Date(timeIntervalSince1970: Double(n)),
                                                    duration: 1, outcome: .succeeded, requestedTasks: ["check"]))
        }
        let all = try await store.builds(forProjectID: project.id)
        #expect(all.count == 2001)
        #expect(TrendAnalyzer().commands(in: all).first?.runCount == 2001)
    }
}
