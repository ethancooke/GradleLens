import Foundation
import Testing
@testable import GradleLensCore

@Suite("Local deep links")
struct DeepLinkTests {
    private let router = DeepLinkRouter()

    private func makeProject(path: String = "/tmp/sample-app", name: String = "sample-app") -> GradleProject {
        GradleProject(
            rootPath: path,
            name: name,
            lastOpenedAt: Date(timeIntervalSince1970: 1_000),
            lastIndexedAt: Date(timeIntervalSince1970: 1_000),
            source: .manual
        )
    }

    private func makeRecord(
        id: UUID = UUID(),
        projectID: String = "/tmp/sample-app",
        startedAt: Date = Date(timeIntervalSince1970: 2_000),
        duration: TimeInterval = 5.0,
        outcome: BuildOutcome = .succeeded,
        requestedTasks: [String] = [":app:test"]
    ) -> BuildRecord {
        BuildRecord(
            id: id,
            projectID: projectID,
            startedAt: startedAt,
            duration: duration,
            outcome: outcome,
            requestedTasks: requestedTasks,
            gradleVersion: "8.10",
            importedAt: startedAt
        )
    }

    private func makeReport(
        startedAt: Date = Date(timeIntervalSince1970: 2_000),
        tasks: [ProfileTask] = [],
        testExecutions: [TestAttemptRecord]? = nil
    ) -> ProfileReport {
        ProfileReport(
            sourcePath: "/tmp/sample-app/build/reports/profile/profile.html",
            startedAt: startedAt,
            requestedTasks: [":app:test"],
            summary: ProfileSummary(
                totalBuildTime: 5.0,
                startup: 0.2,
                settingsAndBuildSrc: 0.3,
                loadingProjects: 0.4,
                configuringProjects: 0.5,
                artifactTransforms: 0.1,
                taskExecution: 3.5
            ),
            configuration: [],
            dependencyResolution: [],
            artifactTransforms: [],
            projectTotals: [],
            tasks: tasks,
            declaredOutcome: .succeeded,
            testExecutions: testExecutions
        )
    }

    @Test("Round-trips all five deep link targets")
    func roundTripAllTargets() throws {
        let runA = UUID()
        let runB = UUID()
        let entryID = UUID()

        let targets: [DeepLinkTarget] = [
            .run(runID: runA),
            .comparison(baselineID: runA, candidateID: runB),
            .task(runID: runA, taskPath: ":app:compileKotlin"),
            .test(runID: runA, caseKey: ":app:test#com.example.AuthTest#rejects expired token[0]"),
            .consoleRange(runID: runA, entryID: entryID, startLine: 2, endLine: 1001),
        ]

        for target in targets {
            let url = DeepLink.url(for: target)
            #expect(url.scheme == "gradlelens")
            let parsed = try DeepLink.parse(url)
            #expect(parsed == target)
        }

        let testURL = DeepLink.url(for: .test(runID: runA, caseKey: ":app:test#com.example.A#b"))
        #expect(testURL.fragment == nil)
        #expect(testURL.absoluteString.contains("%23"))
    }

    @Test("Rejects non-gradlelens schemes, arbitrary paths, traversal, and malformed parameters")
    func securityRejections() {
        let runID = UUID().uuidString.lowercased()
        let entryID = UUID().uuidString.lowercased()
        let oversized = ":" + String(repeating: "a", count: DeepLink.maxQueryValueLength)

        let invalidURLStrings = [
            "file:///etc/passwd",
            "https://example.com/run/\(runID)",
            "http://localhost:8080/run/\(runID)",
            "javascript:alert(1)",
            "gradlelens://open?path=/etc/passwd",
            "gradlelens://exec?cmd=gradlew",
            "gradlelens://run/\(runID)?file=/etc/passwd",
            "gradlelens://run/\(runID)?projectPath=/tmp/other",
            "gradlelens://run/\(runID)/task?path=/etc/passwd",
            "gradlelens://run/\(runID)/task?path=..:app:test",
            "gradlelens://run/\(runID)/task?path=%2e%2e%2fetc%2fpasswd",
            "gradlelens://run/\(runID)/task?path=app:test",
            "gradlelens://run/\(runID)/task?path=:app:test&file=/etc/passwd",
            "gradlelens://run/\(runID)/task?path=:app:a&path=:app:b",
            "gradlelens://run/\(runID)/task?path=\(oversized)",
            "gradlelens://run/\(runID)/test?case=/etc/passwd#A#b",
            "gradlelens://run/\(runID)/test?case=:app:test#noMethod",
            "gradlelens://run/../etc/passwd",
            "gradlelens://run/\(runID)/../compare",
            "gradlelens://run/not-a-uuid",
            "gradlelens://compare?a=bad&b=\(runID)",
            "gradlelens://compare?a=\(runID)",
            "gradlelens://compare/extra?a=\(runID)&b=\(entryID)",
            "gradlelens://run/\(runID)/console?entry=\(entryID)&start=0&end=5",
            "gradlelens://run/\(runID)/console?entry=\(entryID)&start=-1&end=5",
            "gradlelens://run/\(runID)/console?entry=\(entryID)&start=10&end=5",
            "gradlelens://run/\(runID)/console?entry=\(entryID)&start=1&end=1001",
            "gradlelens://run/\(runID)/console?entry=\(entryID)&start=abc&end=5",
            "gradlelens://run/\(runID)/task?path=:app:test%0a:evil",
            "gradlelens://user:pass@run/\(runID)",
            "gradlelens://run:8080/\(runID)",
            "gradlelens://run/\(runID)#fragment",
        ]

        for raw in invalidURLStrings {
            guard let url = URL(string: raw) else { continue }
            #expect(throws: DeepLinkError.self, "Expected rejection for \(raw)") {
                _ = try DeepLink.parse(url)
            }
        }
    }

    @Test("Routes all five valid targets and returns only redacted console lines")
    func routesAllValidTargets() async throws {
        let store = try BuildHistoryStore.inMemory()
        let diagnostics = try PrivateDiagnosticsStore.inMemory()
        let project = makeProject()
        try await store.upsertProject(project)

        let task = ProfileTask(path: ":app:compileKotlin", duration: 1.8, result: .executed)
        let attempt1 = TestAttemptRecord(
            taskPath: ":app:test",
            suiteName: "AuthSuite",
            className: "com.example.AuthTest",
            testName: "checksToken",
            attempt: 1,
            outcome: .failed,
            duration: 0.4,
            failureCount: 1
        )
        let attempt2 = TestAttemptRecord(
            taskPath: ":app:test",
            suiteName: "AuthSuite",
            className: "com.example.AuthTest",
            testName: "checksToken",
            attempt: 2,
            outcome: .passed,
            duration: 0.2,
            failureCount: 0
        )

        let runA = makeRecord(startedAt: Date(timeIntervalSince1970: 2_000))
        let runB = makeRecord(startedAt: Date(timeIntervalSince1970: 3_000))
        try await store.save(
            BuildDetail(record: runA, report: makeReport(tasks: [task], testExecutions: [attempt2, attempt1])),
            stamp: "stamp-a"
        )
        try await store.save(
            BuildDetail(record: runB, report: makeReport(tasks: [task])),
            stamp: "stamp-b"
        )

        let now = Date(timeIntervalSince1970: 5_000)
        let policy = PrivateDiagnosticsPolicy(
            captureConsoleOutput: true,
            retentionDays: 7,
            searchableLineLinksEnabled: true
        )
        let rawConsole = """
            > Task :app:compileKotlin
            password=SUPER_SECRET_PASSWORD_123
            Authorization: Bearer ghp_1234567890abcdef1234567890abcdef1234
            BUILD SUCCESSFUL
            """
        let entry = try #require(
            try await diagnostics.ingest(
                rawText: rawConsole,
                kind: .consoleOutput,
                runID: runA.id,
                projectID: project.id,
                policy: policy,
                now: now
            )
        )

        let runResult = try await router.resolve(
            DeepLink.url(for: .run(runID: runA.id)),
            historyStore: store
        )
        #expect(runResult == .openRun(runA))

        let compareResult = try await router.resolve(
            DeepLink.url(for: .comparison(baselineID: runA.id, candidateID: runB.id)),
            historyStore: store
        )
        #expect(compareResult == .openComparison(baseline: runA, candidate: runB))

        let taskResult = try await router.resolve(
            DeepLink.url(for: .task(runID: runA.id, taskPath: ":app:compileKotlin")),
            historyStore: store
        )
        #expect(taskResult == .openTask(record: runA, task: task))

        let testResult = try await router.resolve(
            DeepLink.url(for: .test(runID: runA.id, caseKey: attempt1.caseKey)),
            historyStore: store
        )
        #expect(testResult == .openTest(record: runA, attempts: [attempt1, attempt2]))

        let legacyUniqueResult = try await router.resolve(
            DeepLink.url(for: .test(runID: runA.id, caseKey: attempt1.legacyCaseKey)),
            historyStore: store
        )
        #expect(legacyUniqueResult == .openTest(record: runA, attempts: [attempt1, attempt2]))

        let consoleResult = try await router.resolve(
            DeepLink.url(for: .consoleRange(runID: runA.id, entryID: entry.id, startLine: 2, endLine: 3)),
            historyStore: store,
            diagnosticsStore: diagnostics,
            diagnosticsPolicy: policy,
            now: now.addingTimeInterval(60)
        )
        guard case .openConsoleRange(let record, let resolvedEntryID, let lines) = consoleResult else {
            Issue.record("Expected openConsoleRange, got \(consoleResult)")
            return
        }
        #expect(record == runA)
        #expect(resolvedEntryID == entry.id)
        #expect(lines.map(\.lineNumber) == [2, 3])
        let joined = lines.map(\.lineText).joined(separator: "\n")
        #expect(!joined.contains("SUPER_SECRET_PASSWORD_123"))
        #expect(!joined.contains("ghp_1234567890abcdef1234567890abcdef1234"))
        #expect(joined.contains("[REDACTED"))
    }

    @Test("Handles forgotten and excluded projects without mutating history")
    func forgottenProjectHandling() async throws {
        let store = try BuildHistoryStore.inMemory()
        let project = makeProject(path: "/Users/dev/secret-project", name: "secret-project")
        try await store.upsertProject(project)
        let record = makeRecord(projectID: project.id)
        try await store.upsertBuild(record)

        let viaParameter = try await router.resolve(
            DeepLink.url(for: .run(runID: record.id)),
            historyStore: store,
            forgottenProjectIDs: [project.id]
        )
        guard case .unavailable(.forgottenProject(let forgottenID)) = viaParameter else {
            Issue.record("Expected forgottenProject, got \(viaParameter)")
            return
        }
        #expect(forgottenID == project.id)
        #expect(!DeepLinkUnavailableReason.forgottenProject(projectID: project.id).message.contains("/Users/dev"))
        #expect(try await store.allProjects().count == 1)
        #expect(try await store.build(id: record.id) == record)

        var rules = ProjectRules()
        rules.excluded.insert(project.id)
        try await store.updateProjects([], rules: rules)

        let viaRules = try await router.resolve(
            DeepLink.url(for: .run(runID: record.id)),
            historyStore: store
        )
        #expect(viaRules == .unavailable(.forgottenProject(projectID: project.id)))

        let crossProjectStore = try BuildHistoryStore.inMemory()
        let projectA = makeProject(path: "/tmp/proj-a", name: "proj-a")
        let projectB = makeProject(path: "/tmp/proj-b", name: "proj-b")
        try await crossProjectStore.upsertProject(projectA)
        try await crossProjectStore.upsertProject(projectB)
        let recA = makeRecord(projectID: projectA.id)
        let recB = makeRecord(projectID: projectB.id)
        try await crossProjectStore.upsertBuild(recA)
        try await crossProjectStore.upsertBuild(recB)

        let crossResult = try await router.resolve(
            DeepLink.url(for: .comparison(baselineID: recA.id, candidateID: recB.id)),
            historyStore: crossProjectStore
        )
        #expect(crossResult == .unavailable(.crossProjectComparison))

        let missingRunID = UUID()
        let missingResult = try await router.resolve(
            DeepLink.url(for: .run(runID: missingRunID)),
            historyStore: store
        )
        #expect(missingResult == .unavailable(.runNotFound(runID: missingRunID)))
    }

    @Test("Handles expired diagnostic entries and missing snapshots")
    func expiredEvidenceHandling() async throws {
        let store = try BuildHistoryStore.inMemory()
        let diagnostics = try PrivateDiagnosticsStore.inMemory()
        let project = makeProject()
        try await store.upsertProject(project)
        let record = makeRecord(projectID: project.id)
        try await store.upsertBuild(record)

        let missingTaskSnapshot = try await router.resolve(
            DeepLink.url(for: .task(runID: record.id, taskPath: ":app:test")),
            historyStore: store
        )
        guard case .unavailable(.evidenceExpired) = missingTaskSnapshot else {
            Issue.record("Expected evidenceExpired for missing task snapshot, got \(missingTaskSnapshot)")
            return
        }

        let missingTestSnapshot = try await router.resolve(
            DeepLink.url(for: .test(runID: record.id, caseKey: ":app:test#com.example.A#b")),
            historyStore: store
        )
        guard case .unavailable(.evidenceExpired) = missingTestSnapshot else {
            Issue.record("Expected evidenceExpired for missing test snapshot, got \(missingTestSnapshot)")
            return
        }

        let t0 = Date(timeIntervalSince1970: 10_000)
        let policy = PrivateDiagnosticsPolicy(
            captureConsoleOutput: true,
            retentionDays: 1,
            searchableLineLinksEnabled: true
        )
        let entry = try #require(
            try await diagnostics.ingest(
                rawText: "line one\nline two",
                kind: .consoleOutput,
                runID: record.id,
                projectID: project.id,
                policy: policy,
                now: t0
            )
        )

        let expiredConsole = try await router.resolve(
            DeepLink.url(for: .consoleRange(runID: record.id, entryID: entry.id, startLine: 1, endLine: 2)),
            historyStore: store,
            diagnosticsStore: diagnostics,
            diagnosticsPolicy: policy,
            now: t0.addingTimeInterval(86_401)
        )
        guard case .unavailable(.evidenceExpired) = expiredConsole else {
            Issue.record("Expected evidenceExpired for expired console entry, got \(expiredConsole)")
            return
        }
    }

    @Test("Refuses console range links when policy disables searchable line links")
    func unpermittedConsoleRange() async throws {
        let store = try BuildHistoryStore.inMemory()
        let diagnostics = try PrivateDiagnosticsStore.inMemory()
        let project = makeProject()
        try await store.upsertProject(project)
        let record = makeRecord(projectID: project.id)
        try await store.upsertBuild(record)

        let enabledPolicy = PrivateDiagnosticsPolicy(
            captureConsoleOutput: true,
            retentionDays: 7,
            searchableLineLinksEnabled: true
        )
        let entry = try #require(
            try await diagnostics.ingest(
                rawText: "line one\nline two",
                kind: .consoleOutput,
                runID: record.id,
                projectID: project.id,
                policy: enabledPolicy
            )
        )

        let defaultOffResult = try await router.resolve(
            DeepLink.url(for: .consoleRange(runID: record.id, entryID: entry.id, startLine: 1, endLine: 2)),
            historyStore: store,
            diagnosticsStore: diagnostics,
            diagnosticsPolicy: .defaultOff
        )
        #expect(defaultOffResult == .unavailable(.consoleRangeNotPermitted))

        let linksOffPolicy = PrivateDiagnosticsPolicy(
            captureConsoleOutput: true,
            retentionDays: 7,
            searchableLineLinksEnabled: false
        )
        let linksOffResult = try await router.resolve(
            DeepLink.url(for: .consoleRange(runID: record.id, entryID: entry.id, startLine: 1, endLine: 2)),
            historyStore: store,
            diagnosticsStore: diagnostics,
            diagnosticsPolicy: linksOffPolicy
        )
        #expect(linksOffResult == .unavailable(.consoleRangeNotPermitted))
    }

    @Test("Disambiguates exact and legacy test deep links across suites")
    func testDeepLinkSuiteDisambiguation() async throws {
        let store = try BuildHistoryStore.inMemory()
        let project = makeProject()
        try await store.upsertProject(project)

        let shop = TestAttemptRecord(
            taskPath: ":distinctSuitesTest",
            suiteName: "shop",
            className: "lab.SharedOrderCase",
            testName: "verifiesCheckout",
            attempt: 1,
            outcome: .failed,
            duration: 0.2,
            failureCount: 1
        )
        let orders = TestAttemptRecord(
            taskPath: ":distinctSuitesTest",
            suiteName: "orders",
            className: "lab.SharedOrderCase",
            testName: "verifiesCheckout",
            attempt: 1,
            outcome: .passed,
            duration: 0.1,
            failureCount: 0
        )

        let record = makeRecord(projectID: project.id, requestedTasks: [":distinctSuitesTest"])
        try await store.save(
            BuildDetail(record: record, report: makeReport(testExecutions: [shop, orders])),
            stamp: "suites-stamp"
        )

        let shopResult = try await router.resolve(
            DeepLink.url(for: .test(runID: record.id, caseKey: shop.caseKey)),
            historyStore: store
        )
        #expect(shopResult == .openTest(record: record, attempts: [shop]))

        let ordersResult = try await router.resolve(
            DeepLink.url(for: .test(runID: record.id, caseKey: orders.caseKey)),
            historyStore: store
        )
        #expect(ordersResult == .openTest(record: record, attempts: [orders]))

        let ambiguousLegacyResult = try await router.resolve(
            DeepLink.url(for: .test(runID: record.id, caseKey: shop.legacyCaseKey)),
            historyStore: store
        )
        #expect(
            ambiguousLegacyResult
                == .unavailable(.itemNotFound("Test link is ambiguous across multiple suites in this run."))
        )
    }
}
