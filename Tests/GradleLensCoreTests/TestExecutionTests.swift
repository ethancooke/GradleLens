import Foundation
import Testing
@testable import GradleLensCore

@Suite("JUnit report inspection")
struct JUnitInspectionTests {
    @Test func mergedAndSeparateAttempts() throws {
        let xml = """
        <testsuites><testsuite name="orders" tests="9">
          <testcase name="retry" time="0.123"><flakyFailure message="secret"/><flakyError/></testcase>
          <testcase name="persistent"><error>secret</error><rerunError/></testcase>
          <testcase name="same" time="-2"><failure/><failure/></testcase>
          <testcase name="same" time="NaN"/>
          <testcase name="pending" time="0"><skipped/></testcase>
          <system-out>secret</system-out>
        </testsuite><testsuite name="other"><testcase name="same"/></testsuite></testsuites>
        """
        let evidence = try SupportingEvidenceReader.junit(xml)
        let report = try #require(evidence.tests)
        #expect(report.entries.map(\.outcome) == [.recovered, .failed, .failed, .passed, .skipped, .passed])
        #expect(report.entries.map(\.retries) == [2, 1, 0, 0, 0, 0])
        #expect(report.entries.map(\.duration) == [0.123, nil, nil, nil, 0, nil])
        #expect(report.failed == 2 && report.recovered == 1 && report.skipped == 1 && report.passed == 2)
        #expect(report.hasRepeatedNames)
        #expect(report.entries.last?.qualifiedName == "other.same")
        #expect(evidence.lines == ["orders.persistent", "orders.same"])
        #expect(!String(describing: evidence).contains("secret"))
    }

    @Test func rejectsMalformedAndUnrelatedFiles() {
        for xml in ["<wrong><testsuite/></wrong>", "<testcase/>", "<testsuite><testcase>",
                    "<testsuite><testcase><testcase/></testcase></testsuite>",
                    "<!DOCTYPE testsuite><testsuite/>"] {
            #expect(throws: GradleLensError.self) { try SupportingEvidenceReader.junit(xml) }
        }
    }

    @Test func allRowsRemainSearchable() throws {
        let xml = "<testsuite>" + (1...100).map { "<testcase name='case\($0)'><failure/></testcase>" }.joined() + "</testsuite>"
        let evidence = try SupportingEvidenceReader.junit(xml)
        #expect(evidence.tests?.entries.count == 100)
        #expect(evidence.tests?.failed == 100)
        #expect(evidence.tests?.entries.last?.name == "case100")
    }
}

@Suite("Gradle test execution probe", .enabled(if: ProcessInfo.processInfo.environment["GRADLELENS_TEST_LAB"] != nil))
struct TestExecutionProbeTests {
    private struct Event: Decodable {
        let task, suite, className, name, result: String
        let startMs, endMs, failures: Int
    }

    private func events(_ name: String, reused: Bool = false) throws -> [Event] {
        let folder = try #require(ProcessInfo.processInfo.environment["GRADLELENS_TEST_LAB"])
        let url = URL(filePath: folder).appendingPathComponent("\(name).log")
        let log = try String(contentsOf: url, encoding: .utf8)
        if reused { #expect(log.contains("Configuration cache entry reused."), "\(name)") }
        if name == "unchanged" { #expect(log.contains("> Task :test UP-TO-DATE")) }
        if name == "restored" { #expect(log.contains("> Task :test FROM-CACHE")) }
        return try log.split(separator: "\n").filter { $0.hasPrefix("CASE ") }.map { line in
            #expect(!line.contains("PRIVATE_"))
            let event = try JSONDecoder().decode(Event.self, from: Data(line.dropFirst(5).utf8))
            #expect(event.startMs > 0 && event.endMs >= event.startMs)
            #expect(event.suite == event.className)
            #expect(event.failures == (event.result == "FAILURE" ? 1 : 0))
            return event
        }
    }

    private func report(_ name: String) async throws -> JUnitReport {
        let folder = try #require(ProcessInfo.processInfo.environment["GRADLELENS_TEST_LAB"])
        let url = URL(filePath: folder).appendingPathComponent("\(name).xml")
        let evidence = try await SupportingEvidenceReader().read(url)
        #expect(!String(describing: evidence).contains("PRIVATE_"))
        return try #require(evidence.tests)
    }

    @Test func uninstrumentedControls() async throws {
        for name in ["first", "separate", "merged"] {
            let control = "control-\(name)"
            #expect(try events(control).isEmpty)
            let original = try await report(control)
            let observed = try await report(name)
            #expect(original.entries.map(\.qualifiedName) == observed.entries.map(\.qualifiedName))
            #expect(original.entries.map(\.outcome) == observed.entries.map(\.outcome))
            #expect(original.entries.map(\.retries) == observed.entries.map(\.retries))
        }
    }

    @Test func cachedReportsAreNotNewExecutions() async throws {
        for name in ["first", "forced"] {
            let rows = try events(name, reused: name == "forced")
            #expect(rows.count == 2)
            #expect(rows.allSatisfy { $0.task == ":test" && $0.className == "lab.PassingTest" })
            #expect(rows.contains { $0.name == "pending" && $0.result == "SKIPPED" })
            #expect(rows.contains { $0.name == "verifiesOrder" && $0.result == "SUCCESS" && $0.endMs - $0.startMs >= 60 })
        }
        for name in ["unchanged", "restored"] {
            #expect(try events(name, reused: true).isEmpty)
            let xml = try await report(name)
            #expect(xml.entries.count == 2 && xml.skipped == 1)
        }
        #expect(try events("clean").isEmpty)
    }

    @Test func retryEventsAndXML() async throws {
        for name in ["separate", "merged", "repeated"] {
            let rows = try events(name, reused: name == "repeated")
            let task = name == "separate" ? ":separateTest" : ":mergedTest"
            #expect(rows.count == 5)
            #expect(rows.allSatisfy { $0.task == task && $0.className == "lab.RetryTest" })
            #expect(rows.filter { $0.name == "alwaysFails" }.map(\.result) == ["FAILURE", "FAILURE"])
            #expect(rows.filter { $0.name == "verifiesOrder" }.map(\.result) == ["FAILURE", "SUCCESS"])
            #expect(rows.contains { $0.name == "passes" && $0.result == "SUCCESS" })
            let xml = try await report(name)
            if name == "separate" {
                #expect(xml.hasRepeatedNames && xml.entries.count == 5 && xml.failed == 3)
                #expect(xml.entries.allSatisfy { $0.retries == 0 })
                #expect(xml.recovered == 0)
            } else {
                #expect(xml.entries.count == 3 && xml.recovered == 1 && xml.failed == 1)
                #expect(xml.entries.contains { $0.name == "alwaysFails" && $0.outcome == .failed && $0.retries == 1 })
                #expect(xml.entries.contains { $0.name == "verifiesOrder" && $0.outcome == .recovered && $0.retries == 1 })
            }
        }
    }
}
