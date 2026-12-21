import Foundation
import Testing
@testable import GradleLensCore

@Suite("Invocation identity")
struct InvocationIdentityTests {
    private func eventsJSON(
        id: String = "11111111-2222-4333-8444-555555555555",
        session: String? = nil,
        outcome: String = "succeeded",
        partial: Bool = false,
        tasks: String = #"[{"path":":compile","result":"executed","startMs":1787000001000,"endMs":1787000002000,"incremental":false,"reasons":[],"changedInputs":[]}]"#
    ) -> String {
        let sessionField = session.map { "\"session\": \"\($0)\"," } ?? ""
        return """
        {
          "schemaVersion": 2,
          "collectorVersion": "0.2.0",
          "id": "\(id)",
          \(sessionField)
          "observedMs": 1787000003000,
          "outcome": "\(outcome)",
          "failure": null,
          "partial": \(partial),
          "scriptFailed": false,
          "requests": ["compile"],
          "exclusions": [],
          "directory": "",
          "gradle": "9.8.2",
          "jdk": "21.0.10",
          "flags": [],
          "branch": null,
          "commit": null,
          "tasks": \(tasks)
        }
        """
    }

    private func launcherJSON(
        session: String? = nil,
        exitCode: Int = 0,
        events: String
    ) -> Data {
        let sessionField = session.map { "\"session\": \"\($0)\"," } ?? ""
        return Data("""
        {
          "schemaVersion": 3,
          \(sessionField)
          "startMs": 1787000000000,
          "endMs": 1787000004000,
          "exitCode": \(exitCode),
          "rerun": false,
          "flags": [],
          "workers": 2,
          "events": \(events)
        }
        """.utf8)
    }

    @Test("Accepts matching launcher and event session UUIDs case-insensitively")
    func matchingSessionPasses() throws {
        let parser = EventParser()
        let session = "AAAAAAAA-BBBB-4CCC-8DDD-EEEEEEEEEEEE"
        let data = launcherJSON(
            session: session.lowercased(),
            events: eventsJSON(session: session)
        )
        let detail = try parser.parse(data, path: "scan-test.json", project: "/tmp/proj")
        #expect(detail.record.id == UUID(uuidString: "11111111-2222-4333-8444-555555555555"))
        #expect(detail.record.context.source == .launcher)
        #expect(detail.record.outcome == .succeeded)
        #expect(detail.record.eligible)
    }

    @Test("Rejects mismatched or one-sided launcher session identities")
    func sessionMismatchRejected() throws {
        let parser = EventParser()
        let sessionA = "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"
        let sessionB = "99999999-8888-4777-8666-555555555555"

        let cases = [
            launcherJSON(session: sessionA, events: eventsJSON(session: sessionB)),
            launcherJSON(session: sessionA, events: eventsJSON(session: nil)),
            launcherJSON(session: nil, events: eventsJSON(session: sessionA)),
        ]

        for data in cases {
            do {
                _ = try parser.parse(data, path: "scan-mismatch.json", project: "/tmp/proj")
                Issue.record("Expected Launcher session identity mismatch error")
            } catch let error as GradleLensError {
                #expect(error.localizedDescription == "Launcher session identity mismatch.")
            }
        }
    }

    @Test("Rejects malformed non-UUID session string")
    func malformedSessionRejected() {
        let parser = EventParser()
        let data = launcherJSON(session: "not-a-uuid", events: eventsJSON(session: "not-a-uuid"))
        #expect(throws: (any Error).self) {
            try parser.parse(data, path: "scan-bad-session.json", project: "/tmp/proj")
        }
    }

    @Test("Preserves backward compatibility for pre-1.5 schema 3 reports without session")
    func pre15Schema3Decodes() throws {
        let parser = EventParser()
        let data = launcherJSON(session: nil, events: eventsJSON(session: nil))
        let detail = try parser.parse(data, path: "scan-legacy-v3.json", project: "/tmp/proj")
        #expect(detail.record.context.source == .launcher)
        #expect(detail.record.outcome == .succeeded)
        #expect(detail.record.eligible)
    }

    @Test("Rejects standalone schema 2 report carrying an unexpected launcher session")
    func standaloneSchema2WithSessionRejected() throws {
        let parser = EventParser()
        let data = Data(eventsJSON(session: "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee").utf8)
        do {
            _ = try parser.parse(data, path: "scan-standalone.json", project: "/tmp/proj")
            Issue.record("Expected rejection for standalone schema 2 carrying a session")
        } catch let error as GradleLensError {
            #expect(error.localizedDescription.contains("Unexpected launcher session"))
        }

        let clean = try parser.parse(Data(eventsJSON(session: nil).utf8), path: "scan-standalone.json", project: "/tmp/proj")
        #expect(clean.record.context.source == .automatic)
    }

    @Test("Rejects duplicate task paths in schema 2 and schema 3 reports")
    func duplicateTaskPathsRejected() {
        let parser = EventParser()
        let dupTasks = """
        [
          {"path":":compile","result":"executed","startMs":1787000001000,"endMs":1787000001500,"incremental":false,"reasons":[],"changedInputs":[]},
          {"path":":compile","result":"executed","startMs":1787000001600,"endMs":1787000002000,"incremental":false,"reasons":[],"changedInputs":[]}
        ]
        """
        #expect(throws: GradleLensError.self) {
            try parser.parse(Data(eventsJSON(tasks: dupTasks).utf8), path: "scan-dup-v2.json", project: "/tmp/proj")
        }
        let session = "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"
        #expect(throws: GradleLensError.self) {
            try parser.parse(launcherJSON(session: session, events: eventsJSON(session: session, tasks: dupTasks)), path: "scan-dup-v3.json", project: "/tmp/proj")
        }
    }

    @Test("Never treats unknown or cancelled outcomes as succeeded or eligible")
    func unknownOutcomeNotEligible() throws {
        let parser = EventParser()

        let autoUnknown = try parser.parse(
            Data(eventsJSON(outcome: "unknown", tasks: "[]").utf8),
            path: "scan-unknown-v2.json",
            project: "/tmp/proj"
        )
        #expect(autoUnknown.record.outcome == .unknown)
        #expect(autoUnknown.record.context.workOutcome == .unknown)
        #expect(!autoUnknown.record.eligible)

        let session = "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"
        let cancelledLauncher = try parser.parse(
            launcherJSON(session: session, exitCode: 143, events: eventsJSON(session: session, outcome: "unknown", tasks: "[]")),
            path: "scan-cancelled-v3.json",
            project: "/tmp/proj"
        )
        #expect(cancelledLauncher.record.outcome == .failed)
        #expect(cancelledLauncher.record.context.workOutcome == .unknown)
        #expect(cancelledLauncher.record.context.exitCode == 143)
        #expect(cancelledLauncher.record.context.partial)
        #expect(cancelledLauncher.record.context.coverage?.clientTiming == .partial)
        #expect(!cancelledLauncher.record.eligible)
    }

    @Test("Bundled bootstrap, JAR and launcher keep schema 2/3 contract and emit session identity")
    func bundledScriptsKeepContract() throws {
        let script = CaptureScriptInstaller.bundledScript()
        #expect(script.contains("com.gradlelens.collector.GradleLensPlugin"))
        #expect(script.contains("gradlelens-collector.jar"))
        #expect(CaptureScriptInstaller.looksLikeCollectorJar(CaptureScriptInstaller.bundledCollectorJar()))

        let launcherURL = try #require(CaptureScriptInstaller.launcherURL)
        let launcher = try String(contentsOf: launcherURL, encoding: .utf8)
        #expect(launcher.contains("\"schemaVersion\":3,\"session\":\"%s\""))
    }
}

@Suite("Invocation identity lab", .enabled(if: ProcessInfo.processInfo.environment["GRADLELENS_IDENTITY_LAB"] != nil))
struct InvocationIdentityLabTests {
    private func indexProject(named name: String, in lab: String) async throws -> (IndexResult, [BuildRecord], BuildHistoryStore) {
        let root = URL(filePath: lab).appendingPathComponent(name, isDirectory: true)
        let store = try BuildHistoryStore.inMemory()
        let project = try await ProjectDiscoveryService().project(at: root, source: .manual)
        try await store.upsertProject(project)
        let (result, _) = try await BuildIndexer().index(project: project, store: store)
        let runs = try await store.builds(forProjectID: project.id)
        return (result, runs, store)
    }

    @Test("Concurrent launcher and automatic runs keep distinct identities")
    func concurrentRuns() async throws {
        let lab = try #require(ProcessInfo.processInfo.environment["GRADLELENS_IDENTITY_LAB"])

        let (launcherResult, launcherRuns, _) = try await indexProject(named: "ConcurrentLauncher", in: lab)
        #expect(launcherResult.issues.isEmpty, "\(launcherResult.issues)")
        #expect(launcherRuns.count == 2)
        #expect(Set(launcherRuns.map(\.id)).count == 2)
        #expect(launcherRuns.allSatisfy { $0.outcome == .succeeded && $0.context.source == .launcher })

        let (autoResult, autoRuns, _) = try await indexProject(named: "ConcurrentAutomatic", in: lab)
        #expect(autoResult.issues.isEmpty, "\(autoResult.issues)")
        #expect(autoRuns.count == 2)
        #expect(Set(autoRuns.map(\.id)).count == 2)
        #expect(autoRuns.allSatisfy { $0.outcome == .succeeded && $0.context.source == .automatic })
    }

    @Test("Configuration-cache reuse creates a fresh run identity and non-stale timestamps")
    func configCacheReuse() async throws {
        let lab = try #require(ProcessInfo.processInfo.environment["GRADLELENS_IDENTITY_LAB"])
        let (result, runs, _) = try await indexProject(named: "ConfigCache", in: lab)
        #expect(result.issues.isEmpty, "\(result.issues)")
        try #require(runs.count == 2)
        #expect(Set(runs.map(\.id)).count == 2)
        let ordered = runs.sorted { $0.startedAt < $1.startedAt }
        #expect(ordered[1].startedAt >= ordered[0].startedAt)
        #expect(ordered.allSatisfy { $0.outcome == .succeeded && $0.context.source == .launcher && $0.eligible })
    }

    @Test("Composite build produces one report per invocation with distinct included task paths")
    func compositeBuild() async throws {
        let lab = try #require(ProcessInfo.processInfo.environment["GRADLELENS_IDENTITY_LAB"])
        let (result, runs, store) = try await indexProject(named: "Composite", in: lab)
        #expect(result.issues.isEmpty, "\(result.issues)")
        try #require(runs.count == 2)
        #expect(Set(runs.map(\.id)).count == 2)
        for run in runs {
            let detail = try await store.detail(for: run)
            let paths = try #require(detail.report?.tasks.map(\.path))
            #expect(paths.contains(":compile"))
            #expect(paths.contains(":tools:compile"))
            #expect(paths.contains(":packageTools"))
            #expect(Set(paths).count == paths.count)
        }
        let includedRunsDir = URL(filePath: lab).appendingPathComponent("Composite/tools/.gradle/gradlelens")
        #expect(!FileManager.default.fileExists(atPath: includedRunsDir.path))
    }

    @Test("Cancelled and unwritable runs produce no false successes or import errors")
    func cancelledAndUnwritable() async throws {
        let lab = try #require(ProcessInfo.processInfo.environment["GRADLELENS_IDENTITY_LAB"])

        let (cancelledResult, cancelledRuns, _) = try await indexProject(named: "Cancelled", in: lab)
        #expect(cancelledResult.issues.isEmpty, "\(cancelledResult.issues)")
        #expect(cancelledRuns.allSatisfy { $0.outcome != .succeeded && !$0.eligible })

        let (danglingResult, danglingRuns, _) = try await indexProject(named: "DanglingSession", in: lab)
        #expect(danglingResult.issues.isEmpty, "\(danglingResult.issues)")
        #expect(danglingRuns.isEmpty)

        let (uwLauncherResult, uwLauncherRuns, _) = try await indexProject(named: "UnwritableLauncher", in: lab)
        #expect(uwLauncherResult.issues.isEmpty, "\(uwLauncherResult.issues)")
        #expect(uwLauncherRuns.isEmpty)

        let (uwAutoResult, uwAutoRuns, _) = try await indexProject(named: "UnwritableAuto", in: lab)
        #expect(uwAutoResult.issues.isEmpty, "\(uwAutoResult.issues)")
        #expect(uwAutoRuns.isEmpty)
    }
}
