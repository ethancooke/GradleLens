import Foundation
import Testing
@testable import GradleLensCore

@Suite("Live test capture (4.1)")
struct TestCaptureTests {
    private static func makeV2Report(
        outcome: String = "succeeded",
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
          "collectorVersion": "0.3.0",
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

        #expect(attempts[3].testName == "verifiesOrder")
        #expect(attempts[3].attempt == 2)
        #expect(attempts[3].outcome == .passed)
        #expect(attempts[3].failureCount == 0)
        #expect(attempts[2].caseKey == attempts[3].caseKey)
        #expect(attempts[2].id != attempts[3].id)

        #expect(attempts[4].attempt == 1 && attempts[4].outcome == .failed)
        #expect(attempts[5].attempt == 2 && attempts[5].outcome == .failed)
        #expect(attempts[6].outcome == .unknown)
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

    @Test("Real Gradle TestLab capture verifies all 5 scenarios through BuildIndexer and BuildHistoryStore")
    func realGradleTestCaptureLab() async throws {
        guard let labPath = ProcessInfo.processInfo.environment["GRADLELENS_TEST_CAPTURE_LAB"],
              !labPath.isEmpty else {
            return
        }
        let lab = URL(fileURLWithPath: labPath, isDirectory: true)
        let scenarios: [String] = ["passing", "up-to-date", "restored", "retries", "retries-cc-reuse"]
        var indexed: [String: BuildDetail] = [:]

        for name in scenarios {
            let scenarioRoot = lab.appendingPathComponent("scenarios/\(name)", isDirectory: true)
            let store = try BuildHistoryStore.inMemory()
            let project = GradleProject(rootPath: scenarioRoot.path, name: "TestLab-\(name)", lastOpenedAt: .now, source: .manual)
            try await store.upsertProject(project)
            let (result, _) = try await BuildIndexer().index(project: project, store: store)
            #expect(result.imported == 1, "scenario \(name): expected 1 imported run, got \(result)")
            #expect(result.issues.isEmpty, "scenario \(name): unexpected issues \(result.issues)")
            let builds = try await store.builds(forProjectID: project.id)
            #expect(builds.count == 1)
            indexed[name] = try await store.detail(for: builds[0])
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
            #expect(vo[0].attempt == 1 && vo[0].outcome == .failed && vo[0].failureCount == 1)
            #expect(vo[1].attempt == 2 && vo[1].outcome == .passed && vo[1].failureCount == 0)

            let af = rows.filter { $0.testName == "alwaysFails" }.sorted { $0.attempt < $1.attempt }
            #expect(af.count == 2)
            #expect(af[0].attempt == 1 && af[0].outcome == .failed && af[0].failureCount == 1)
            #expect(af[1].attempt == 2 && af[1].outcome == .failed && af[1].failureCount == 1)

            let ps = rows.filter { $0.testName == "passes" }
            #expect(ps.count == 1 && ps[0].attempt == 1 && ps[0].outcome == .passed && ps[0].failureCount == 0)
        }
    }
}
