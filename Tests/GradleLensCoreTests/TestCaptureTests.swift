import Foundation
import Testing
@testable import GradleLensCore

@Suite("Live test capture (4.1)")
struct TestCaptureTests {
    private static func makeV2Report(
        outcome: String = "succeeded",
        collector: String = "0.3.0",
        partial: Bool = false,
        tasks: String = #"[{"path":":test","result":"executed","startMs":1787000001000,"endMs":1787000003000,"incremental":false,"reasons":[],"changedInputs":[]}]"#,
        testsFragment: String? = nil,
        testsPartial: Bool? = nil
    ) -> Data {
        var extra = ""
        if let testsFragment {
            extra += ",\n  \"tests\": \(testsFragment)"
        }
        if let testsPartial {
            extra += ",\n  \"testsPartial\": \(testsPartial)"
        }
        return Data("""
        {
          "schemaVersion": 2,
          "collectorVersion": "\(collector)",
          "id": "\(UUID().uuidString.lowercased())",
          "observedMs": 1787000004000,
          "outcome": "\(outcome)",
          "failure": \(outcome == "failed" ? "\"AssertionError\"" : "null"),
          "partial": \(partial),
          "scriptFailed": false,
          "requests": ["test"],
          "exclusions": [],
          "directory": "",
          "gradle": "9.8.2",
          "jdk": "21.0.10",
          "flags": ["configuration cache"],
          "branch": null,
          "commit": null,
          "tasks": \(tasks)\(extra)
        }
        """.utf8)
    }

    @Test("Decodes passing, failing, skipped and repeated test attempts")
    func decodesMixedAndRepeatedAttempts() throws {
        let testsJSON = """
        [
          {"task":":app:test","suite":"lab.PassingTest","className":"lab.PassingTest","name":"verifiesOrder","attempt":1,"result":"passed","startMs":1787000001200,"endMs":1787000001275,"failures":0},
          {"task":":app:test","suite":"lab.PassingTest","className":"lab.PassingTest","name":"pending","attempt":1,"result":"skipped","startMs":1787000001280,"endMs":1787000001280,"failures":0},
          {"task":":app:test","suite":"lab.RetryTest","className":"lab.RetryTest","name":"verifiesOrder","attempt":1,"result":"failed","startMs":1787000001300,"endMs":1787000001320,"failures":1},
          {"task":":app:test","suite":"lab.RetryTest","className":"lab.RetryTest","name":"verifiesOrder","attempt":2,"result":"passed","startMs":1787000001330,"endMs":1787000001345,"failures":0},
          {"task":":app:test","suite":"lab.RetryTest","className":"lab.RetryTest","name":"alwaysFails","attempt":1,"result":"failed","startMs":1787000001350,"endMs":1787000001360,"failures":1},
          {"task":":app:test","suite":"lab.RetryTest","className":"lab.RetryTest","name":"alwaysFails","attempt":2,"result":"failed","startMs":1787000001370,"endMs":1787000001385,"failures":1},
          {"task":":app:test","suite":"lab.RetryTest","className":"lab.RetryTest","name":"other","attempt":1,"result":"mystery","startMs":1787000001390,"endMs":1787000001395,"failures":0}
        ]
        """
        let data = Self.makeV2Report(outcome: "failed", testsFragment: testsJSON)
        let detail = try EventParser().parse(data, path: "scan.json", project: "p")
        let report = try #require(detail.report)
        let attempts = try #require(report.testExecutions)

        #expect(detail.record.context.coverage?.tests == .observed)
        #expect(attempts.count == 7)
        #expect(attempts[0].outcome == .passed)
        #expect(attempts[0].attempt == 1)
        #expect(attempts[0].modulePath == ":app")
        #expect(abs(attempts[0].duration - 0.075) < 0.000_1)
        #expect(abs((attempts[0].startOffset ?? -1) - 0.2) < 0.000_1)

        #expect(attempts[1].outcome == .skipped)
        #expect(attempts[1].duration == 0)

        #expect(attempts[2].testName == "verifiesOrder")
        #expect(attempts[2].attempt == 1)
        #expect(attempts[2].outcome == .failed)
        #expect(attempts[2].failureCount == 1)
        #expect(attempts[2].retryEvidence == .none)

        #expect(attempts[3].testName == "verifiesOrder")
        #expect(attempts[3].attempt == 2)
        #expect(attempts[3].outcome == .passed)
        #expect(attempts[3].failureCount == 0)
        #expect(attempts[3].retryEvidence == .ambiguous)
        #expect(attempts[2].caseKey == attempts[3].caseKey)
        #expect(attempts[2].id != attempts[3].id)

        #expect(attempts[4].attempt == 1 && attempts[4].outcome == .failed && attempts[4].retryEvidence == .none)
        #expect(attempts[5].attempt == 2 && attempts[5].outcome == .failed && attempts[5].retryEvidence == .ambiguous)
        #expect(attempts[6].outcome == .unknown)
    }

    @Test("A legacy retry flag cannot confirm a repeat or hide a failure")
    func legacyRetryFlagIsAmbiguous() throws {
        let testsJSON = """
        [
          {"task":":distinctSuitesTest","suite":"shop","className":"lab.SharedOrderCase","name":"verifiesCheckout","attempt":1,"result":"failed","startMs":1787000001200,"endMs":1787000001220,"failures":1},
          {"task":":distinctSuitesTest","suite":"orders","className":"lab.SharedOrderCase","name":"verifiesCheckout","attempt":1,"result":"passed","startMs":1787000001230,"endMs":1787000001250,"failures":0},
          {"task":":confirmedRetryTest","suite":"lab.RetryTest","className":"lab.RetryTest","name":"verifiesOrder","attempt":1,"result":"failed","startMs":1787000001300,"endMs":1787000001310,"failures":1,"retryConfirmed":true},
          {"task":":confirmedRetryTest","suite":"lab.RetryTest","className":"lab.RetryTest","name":"verifiesOrder","attempt":2,"result":"passed","startMs":1787000001320,"endMs":1787000001330,"failures":0,"retryConfirmed":true},
          {"task":":separateTest","suite":"lab.RetryTest","className":"lab.RetryTest","name":"verifiesOrder","attempt":1,"result":"failed","startMs":1787000001400,"endMs":1787000001410,"failures":1},
          {"task":":separateTest","suite":"lab.RetryTest","className":"lab.RetryTest","name":"verifiesOrder","attempt":2,"result":"passed","startMs":1787000001420,"endMs":1787000001430,"failures":0,"retryConfirmed":false}
        ]
        """
        let data = Self.makeV2Report(outcome: "failed", collector: "0.5.1", testsFragment: testsJSON)
        let detail = try EventParser().parse(data, path: "scan.json", project: "p")
        let attempts = try #require(detail.report?.testExecutions)

        let shop = attempts[0]
        let orders = attempts[1]
        #expect(shop.caseKey == ":distinctSuitesTest#shop#lab.SharedOrderCase#verifiesCheckout")
        #expect(orders.caseKey == ":distinctSuitesTest#orders#lab.SharedOrderCase#verifiesCheckout")
        #expect(shop.caseKey != orders.caseKey)
        #expect(shop.legacyCaseKey == orders.legacyCaseKey)
        #expect(shop.id != orders.id)
        #expect(shop.outcome == .failed && orders.outcome == .passed)
        #expect(shop.retryEvidence == .none && orders.retryEvidence == .none)

        #expect(attempts[2].retryEvidence == .none)
        #expect(attempts[3].retryEvidence == .ambiguous)
        #expect(attempts[4].retryEvidence == .none)
        #expect(attempts[5].retryEvidence == .ambiguous)
    }

    @Test("Only an unbroken sequence of confirmed retries can resolve a failure")
    func mixedRetryEvidence() throws {
        func row(_ attempt: Int, _ outcome: TestAttemptOutcome, _ evidence: TestRetryEvidence) -> TestAttemptRecord {
            TestAttemptRecord(taskPath: ":test", suiteName: "Suite", className: "Case", testName: "check",
                              attempt: attempt, outcome: outcome, duration: 1, retryEvidence: evidence)
        }
        let first = row(1, .failed, .none)
        let second = row(2, .failed, .confirmed)
        let third = row(3, .passed, .confirmed)
        let data = try JSONEncoder().encode([first, second, third])
        let decoded = try JSONDecoder().decode([TestAttemptRecord].self, from: data)
        #expect(TestCaseSummary.summarize(decoded).first?.passedOnRetry == true)
        let legacy = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "confirmedAttempt", with: "confirmed")
        let cached = try JSONDecoder().decode([TestAttemptRecord].self, from: Data(legacy.utf8))
        for rows in [cached, [first, second, row(3, .passed, .ambiguous)],
                     [first, row(2, .failed, .ambiguous), third], [first, third]] {
            let summary = try #require(TestCaseSummary.summarize(rows).first)
            #expect(summary.finalOutcome == .failed)
            #expect(summary.hasAmbiguousRepeat)
            #expect(!summary.passedOnRetry)
        }
    }

    @Test("Old snapshot without retryEvidence decodes cleanly and preserves failures after store restart")
    func legacySnapshotWithoutRetryEvidencePreservesFailureAcrossRestart() async throws {
        let oldJSON = Data("""
        [
          {"taskPath":":app:test","suiteName":"lab.RetryTest","className":"lab.RetryTest","testName":"verifiesOrder","attempt":1,"outcome":"failed","duration":0.2,"failureCount":1},
          {"taskPath":":app:test","suiteName":"lab.RetryTest","className":"lab.RetryTest","testName":"verifiesOrder","attempt":2,"outcome":"passed","duration":0.15,"failureCount":0}
        ]
        """.utf8)
        let decoded = try JSONDecoder().decode([TestAttemptRecord].self, from: oldJSON)
        #expect(decoded.count == 2)
        #expect(decoded.allSatisfy { $0.retryEvidence == .none })

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("GradleLens-retry-restart-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("history.sqlite")

        let record = BuildRecord(
            projectID: dir.path,
            startedAt: Date(timeIntervalSince1970: 1_760_000_000),
            duration: 5,
            outcome: .failed,
            requestedTasks: [":app:test"]
        )
        let report = ProfileReport(
            sourcePath: dir.appendingPathComponent("scan.json").path,
            startedAt: record.startedAt,
            requestedTasks: [":app:test"],
            summary: ProfileSummary(
                totalBuildTime: 5,
                startup: 0,
                settingsAndBuildSrc: 0,
                loadingProjects: 0,
                configuringProjects: 0,
                artifactTransforms: 0,
                taskExecution: 5
            ),
            configuration: [],
            dependencyResolution: [],
            artifactTransforms: [],
            projectTotals: [],
            tasks: [ProfileTask(path: ":app:test", duration: 5, result: .failed)],
            declaredOutcome: .failed,
            testExecutions: decoded
        )

        do {
            let store = try BuildHistoryStore(databaseURL: dbURL)
            try await store.upsertProject(GradleProject(rootPath: dir.path, name: "restart-test", lastOpenedAt: .now, source: .manual))
            try await store.save(BuildDetail(record: record, report: report), stamp: "old-stamp")
        }

        let reopened = try BuildHistoryStore(databaseURL: dbURL)
        let fetched = try #require(try await reopened.build(id: record.id))
        let reloadedDetail = try await reopened.detail(for: fetched)
        let reloadedTests = try #require(reloadedDetail.report?.testExecutions)
        let summaries = TestCaseSummary.summarize(reloadedTests)
        #expect(summaries.count == 1)
        #expect(summaries[0].finalOutcome == .failed)
        #expect(summaries[0].passedOnRetry == false)
        #expect(summaries[0].hasAmbiguousRepeat == true)
    }

    @Test("Pre-4.1 reports omit tests cleanly as nil and missing coverage")
    func pre41ReportWithoutTests() throws {
        let data = Self.makeV2Report(testsFragment: nil)
        let detail = try EventParser().parse(data, path: "scan.json", project: "p")
        #expect(detail.report?.testExecutions == nil)
        #expect(detail.record.context.coverage?.tests == .missing)
    }

    @Test("Explicit empty tests array marks coverage as empty, distinct from missing")
    func explicitEmptyTestsArray() throws {
        let data = Self.makeV2Report(testsFragment: "[]")
        let detail = try EventParser().parse(data, path: "scan.json", project: "p")
        #expect(detail.report?.testExecutions == [])
        #expect(detail.record.context.coverage?.tests == .empty)
    }

    @Test("Partial test capture surfaces partial coverage without corrupting task coverage")
    func partialTestsCoverage() throws {
        let oneTest = #"[{"task":":test","suite":"S","className":"S","name":"t","attempt":1,"result":"passed","startMs":1787000001200,"endMs":1787000001250,"failures":0}]"#
        let truncated = Self.makeV2Report(testsFragment: oneTest, testsPartial: true)
        let detail = try EventParser().parse(truncated, path: "scan.json", project: "p")
        #expect(detail.report?.testExecutions?.count == 1)
        #expect(detail.record.context.coverage?.tests == .partial)
        #expect(detail.record.context.coverage?.tasks == .observed)

        let eventPartial = Self.makeV2Report(partial: true, testsFragment: oneTest)
        let detail2 = try EventParser().parse(eventPartial, path: "scan2.json", project: "p")
        #expect(detail2.record.context.coverage?.tests == .partial)
        #expect(detail2.record.context.coverage?.tasks == .partial)

        let missingPartial = Self.makeV2Report(testsFragment: nil, testsPartial: true)
        let detail3 = try EventParser().parse(missingPartial, path: "scan3.json", project: "p")
        #expect(detail3.report?.testExecutions == nil)
        #expect(detail3.record.context.coverage?.tests == .partial)
    }

    @Test("Up-to-date and from-cache test runs never attach stale JUnit XML files")
    func upToDateAndFromCacheNeverAttachStaleXML() async throws {
        for taskResult in ["upToDate", "fromCache"] {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("GradleLens-stale-junit-\(UUID().uuidString)")
            let runsDir = root.appendingPathComponent(".gradle/gradlelens/runs", isDirectory: true)
            let junitDir = root.appendingPathComponent("build/test-results/test", isDirectory: true)
            try FileManager.default.createDirectory(at: runsDir, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: junitDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }

            try "rootProject.name = \"stale-test\"".write(
                to: root.appendingPathComponent("settings.gradle"),
                atomically: true,
                encoding: .utf8
            )
            // Place a stale/restored JUnit XML file on disk alongside the run report.
            let staleXML = """
            <?xml version="1.0" encoding="UTF-8"?>
            <testsuite name="lab.PassingTest" tests="1" skipped="0" failures="0" errors="0" time="0.075">
              <testcase name="verifiesOrder" classname="lab.PassingTest" time="0.075"/>
            </testsuite>
            """
            try staleXML.write(
                to: junitDir.appendingPathComponent("TEST-lab.PassingTest.xml"),
                atomically: true,
                encoding: .utf8
            )

            let tasks = #"[{"path":":test","result":"\#(taskResult)","startMs":1787000001000,"endMs":1787000001100,"incremental":false,"reasons":[],"changedInputs":[]}]"#
            let reportData = Self.makeV2Report(tasks: tasks, testsFragment: "null")
            try reportData.write(to: runsDir.appendingPathComponent("scan-\(taskResult).json"))

            let store = try BuildHistoryStore.inMemory()
            let project = GradleProject(rootPath: root.path, name: "stale-test", lastOpenedAt: .now, source: .manual)
            try await store.upsertProject(project)
            let (result, _) = try await BuildIndexer().index(project: project, store: store)
            #expect(result.imported == 1)
            #expect(result.issues.isEmpty)

            let builds = try await store.builds(forProjectID: project.id)
            #expect(builds.count == 1)
            let detail = try await store.detail(for: builds[0])
            #expect(detail.report?.tasks.first?.result == (taskResult == "upToDate" ? .upToDate : .fromCache))
            #expect(detail.report?.testExecutions == nil)
            #expect(detail.record.context.coverage?.tests == .missing)
        }
    }

    @Test("Rejects invalid test rows (empty names, invalid attempt, reversed timestamps, negative failures, >20k rows)")
    func rejectsInvalidTestRows() throws {
        let invalidPayloads: [String] = [
            #"[{"task":"","suite":"S","className":"S","name":"t","attempt":1,"result":"passed","startMs":1787000001000,"endMs":1787000001010,"failures":0}]"#,
            #"[{"task":":test","suite":"S","className":"S","name":"","attempt":1,"result":"passed","startMs":1787000001000,"endMs":1787000001010,"failures":0}]"#,
            #"[{"task":":test","suite":"S","className":"S","name":"t","attempt":0,"result":"passed","startMs":1787000001000,"endMs":1787000001010,"failures":0}]"#,
            #"[{"task":":test","suite":"S","className":"S","name":"t","attempt":1,"result":"passed","startMs":1787000002000,"endMs":1787000001000,"failures":0}]"#,
            #"[{"task":":test","suite":"S","className":"S","name":"t","attempt":1,"result":"failed","startMs":1787000001000,"endMs":1787000001010,"failures":-1}]"#,
            #"[{"task":":test","suite":"S","className":"S","name":"t","attempt":1,"result":"passed","startMs":-5,"endMs":1787000001010,"failures":0}]"#,
        ]
        for payload in invalidPayloads {
            #expect(throws: GradleLensError.self) {
                try EventParser().parse(Self.makeV2Report(testsFragment: payload), path: "bad.json", project: "p")
            }
        }

        let row = #"{"task":":test","suite":"S","className":"S","name":"t","attempt":1,"result":"passed","startMs":1787000001000,"endMs":1787000001000,"failures":0}"#
        let oversized = "[" + Array(repeating: row, count: 20_001).joined(separator: ",") + "]"
        #expect(throws: GradleLensError.self) {
            try EventParser().parse(Self.makeV2Report(testsFragment: oversized), path: "huge.json", project: "p")
        }
    }

    @Test("Real Gradle TestLab capture verifies all 7 scenarios through BuildIndexer and BuildHistoryStore")
    func realGradleTestCaptureLab() async throws {
        let env = ProcessInfo.processInfo.environment
        let requireLab = env["GRADLELENS_REQUIRE_LAB"] == "1"
        let labPath = env["GRADLELENS_TEST_CAPTURE_LAB"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !labPath.isEmpty else {
            if requireLab {
                Issue.record("GRADLELENS_REQUIRE_LAB=1 requires GRADLELENS_TEST_CAPTURE_LAB to be set to an existing directory.")
            }
            return
        }
        var labIsDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: labPath, isDirectory: &labIsDir), labIsDir.boolValue else {
            Issue.record("GRADLELENS_TEST_CAPTURE_LAB does not point to an existing directory: \(labPath)")
            return
        }
        let lab = URL(fileURLWithPath: labPath, isDirectory: true)
        let scenarios: [String] = ["passing", "up-to-date", "restored", "retries", "retries-cc-reuse", "distinct-suites", "independent"]
        var indexed: [String: BuildDetail] = [:]

        let db = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: db, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: db) }
        for name in scenarios {
            let scenarioRoot = lab.appendingPathComponent("scenarios/\(name)", isDirectory: true)
            var scenarioIsDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: scenarioRoot.path, isDirectory: &scenarioIsDir), scenarioIsDir.boolValue else {
                Issue.record("Missing scenario directory: \(name)")
                continue
            }
            let url = db.appendingPathComponent(name + ".sqlite")
            let store = try BuildHistoryStore(databaseURL: url)
            let project = GradleProject(rootPath: scenarioRoot.path, name: "TestLab-\(name)", lastOpenedAt: .now, source: .manual)
            try await store.upsertProject(project)
            let (result, _) = try await BuildIndexer().index(project: project, store: store)
            #expect(result.imported == 1, "scenario \(name): expected 1 imported run, got \(result)")
            #expect(result.issues.isEmpty, "scenario \(name): unexpected issues \(result.issues)")
            let reopened = try BuildHistoryStore(databaseURL: url)
            let builds = try await reopened.builds(forProjectID: project.id)
            #expect(builds.count == 1)
            let record = try #require(builds.first)
            indexed[name] = try await reopened.detail(for: record)
        }

        // 1. passing: live tests captured with passed + skipped attempts.
        let passing = try #require(indexed["passing"])
        #expect(passing.record.outcome == .succeeded)
        #expect(passing.record.context.coverage?.tests == .observed)
        let passingTests = try #require(passing.report?.testExecutions)
        #expect(passingTests.count == 2)
        let verifies = try #require(passingTests.first { $0.testName == "verifiesOrder" })
        #expect(verifies.taskPath == ":test")
        #expect(verifies.className == "lab.PassingTest")
        #expect(verifies.attempt == 1)
        #expect(verifies.outcome == .passed)
        #expect(verifies.failureCount == 0)
        #expect(verifies.duration >= 0.05)
        let pending = try #require(passingTests.first { $0.testName == "pending" })
        #expect(pending.taskPath == ":test")
        #expect(pending.className == "lab.PassingTest")
        #expect(pending.attempt == 1)
        #expect(pending.outcome == .skipped)

        // 2. up-to-date: JUnit XML exists on disk, task UP-TO-DATE, ZERO live tests attached.
        let upToDate = try #require(indexed["up-to-date"])
        #expect(upToDate.record.outcome == .succeeded)
        #expect(upToDate.report?.tasks.first { $0.path == ":test" }?.result == .upToDate)
        #expect(upToDate.report?.testExecutions == nil)
        #expect(upToDate.record.context.coverage?.tests == .missing)
        #expect(FileManager.default.fileExists(atPath: lab.appendingPathComponent("scenarios/up-to-date/junit-present.xml").path))

        // 3. restored: clean outputs + FROM-CACHE, JUnit XML restored, ZERO live tests attached.
        let restored = try #require(indexed["restored"])
        #expect(restored.record.outcome == .succeeded)
        #expect(restored.report?.tasks.first { $0.path == ":test" }?.result == .fromCache)
        #expect(restored.report?.testExecutions == nil)
        #expect(restored.record.context.coverage?.tests == .missing)
        #expect(FileManager.default.fileExists(atPath: lab.appendingPathComponent("scenarios/restored/junit-present.xml").path))

        // 4. retries & 5. retries-cc-reuse: failing + retried attempts captured, exit 1 preserved.
        for name in ["retries", "retries-cc-reuse"] {
            let detail = try #require(indexed[name], "missing \(name)")
            #expect(detail.record.outcome == .failed, "\(name) should fail")
            #expect(detail.record.context.coverage?.tests == .observed, "\(name) should observe tests")
            let rows = try #require(detail.report?.testExecutions)
            #expect(rows.count == 5, "\(name) expected 5 attempts, got \(rows.count)")

            let vo = rows.filter { $0.testName == "verifiesOrder" }.sorted { $0.attempt < $1.attempt }
            #expect(vo.count == 2)
            #expect(vo[0].attempt == 1 && vo[0].outcome == .failed && vo[0].failureCount == 1 && vo[0].retryEvidence == .none)
            #expect(vo[1].attempt == 2 && vo[1].outcome == .passed && vo[1].failureCount == 0 && vo[1].retryEvidence == .ambiguous)

            let af = rows.filter { $0.testName == "alwaysFails" }.sorted { $0.attempt < $1.attempt }
            #expect(af.count == 2)
            #expect(af[0].attempt == 1 && af[0].outcome == .failed && af[0].failureCount == 1 && af[0].retryEvidence == .none)
            #expect(af[1].attempt == 2 && af[1].outcome == .failed && af[1].failureCount == 1 && af[1].retryEvidence == .ambiguous)

            let ps = rows.filter { $0.testName == "passes" }
            #expect(ps.count == 1 && ps[0].attempt == 1 && ps[0].outcome == .passed && ps[0].failureCount == 0)
        }

        let distinct = try #require(indexed["distinct-suites"], "missing distinct-suites")
        #expect(distinct.record.outcome == .failed)
        let distinctRows = try #require(distinct.report?.testExecutions)
        #expect(distinctRows.count == 2)
        let shop = try #require(distinctRows.first { $0.suiteName.split(separator: ">").map { $0.trimmingCharacters(in: .whitespaces) }.contains("shop") })
        let orders = try #require(distinctRows.first { $0.suiteName.split(separator: ">").map { $0.trimmingCharacters(in: .whitespaces) }.contains("orders") })
        #expect(shop.caseKey != orders.caseKey)
        #expect(shop.outcome == .failed && shop.attempt == 1)
        #expect(orders.outcome == .passed && orders.attempt == 1)
        let distinctSummaries = TestCaseSummary.summarize(distinctRows)
        #expect(distinctSummaries.count == 2)
        #expect(distinctSummaries.filter { $0.finalOutcome == .failed }.count == 1)
        #expect(distinctSummaries.filter { $0.passedOnRetry }.isEmpty)
        let shopLink = DeepLink.url(for: .test(runID: distinct.record.id, caseKey: shop.caseKey))
        #expect(try DeepLink.parse(shopLink) == .test(runID: distinct.record.id, caseKey: shop.caseKey))

        let independent = try #require(indexed["independent"])
        #expect(independent.record.outcome == .failed)
        let rows = try #require(independent.report?.testExecutions)
        #expect(rows.map(\.outcome) == [.failed, .passed])
        #expect(rows.map(\.retryEvidence) == [.none, .ambiguous])
        let summary = try #require(TestCaseSummary.summarize(rows).first)
        #expect(summary.finalOutcome == .failed)
        #expect(summary.hasAmbiguousRepeat)
        #expect(!summary.passedOnRetry)
        let history = try #require(TestHistoryAnalyzer.history(for: summary.caseKey, in: [independent]))
        #expect(history.failedRunCount == 1)
        #expect(history.withinRunRetryCount == 0)
        let state = TestExplorerState(attempts: rows)
        #expect(state.filteredCases(using: TestExplorerState.initialFilter(for: state.cases)) == [summary])
        let link = DeepLinkTarget.test(runID: independent.record.id, caseKey: summary.caseKey)
        #expect(try DeepLink.parse(DeepLink.url(for: link)) == link)

        let store = try BuildHistoryStore(databaseURL: db.appendingPathComponent("independent.sqlite"))
        let server = LocalMCPServer(
            historyStore: store,
            policy: MCPAccessPolicy(enabled: true, allowedProjectIDs: [independent.record.projectID])
        )
        let request = MCPRequest(id: .int(1), method: "tools/call", params: [
            "name": .string("query_test_outcomes"),
            "arguments": .object([
                "project_id": .string(independent.record.projectID),
                "run_id": .string(independent.record.id.uuidString),
            ]),
        ])
        let response = await server.handleMessage(try JSONEncoder().encode(request))
        let result = try JSONDecoder().decode(MCPResponse.self, from: response)
        let content = result.result?.objectValue?["structuredContent"]?.objectValue
        let outcomes = try #require(content?["outcomes"]?.arrayValue)
        #expect(outcomes.compactMap { $0.objectValue?["outcome"]?.stringValue } == ["failed", "passed"])
        #expect(outcomes.compactMap { $0.objectValue?["retry_evidence"]?.stringValue } == ["none", "ambiguous"])
        #expect(outcomes.allSatisfy { $0.objectValue?["case_key"]?.stringValue == summary.caseKey })
    }
}
