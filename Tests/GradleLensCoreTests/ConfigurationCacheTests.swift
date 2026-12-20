import Foundation
import Testing
@testable import GradleLensCore

@Suite("Configuration cache log evidence")
struct ConfigurationCacheTests {
    private let prefix = "Calculating task graph as configuration cache cannot be reused because "

    @Test func redactsInputsAndKeepsLineNumbers() throws {
        let cases: [(String, ConfigurationCacheEvidence.Reason)] = [
            ("Gradle property 'TOKEN' has changed.", .property),
            ("file '/Users/private/TOKEN' has changed.", .file),
            ("init script 'TOKEN' has been added.", .initScript),
            ("init script 'TOKEN' has been removed.", .initScript),
            ("a private reason TOKEN.", .other)
        ]
        for (message, reason) in cases {
            let log = "\u{1B}[33m\(prefix)\(message)\u{1B}[0m\r\nBUILD FAILED in 1s\r\nConfiguration cache entry stored.\r\n"
            let report = try SupportingEvidenceReader.log(log)
            let cache = try #require(report.configurationCache)
            #expect(cache.reason == reason)
            #expect(cache.outcome == .stored)
            #expect(report.lines == ["Line 1 · \(reason.rawValue)", "Line 2 · Build failed", "Line 3 · Configuration cache stored"])
        }
    }

    @Test func missingConflictingAndUnrecognizedEvidence() throws {
        let noEntry = "Calculating task graph as no cached configuration is available for tasks: private"
        let report = try SupportingEvidenceReader.log("\(noEntry)\nBUILD FAILED")
        #expect(report.configurationCache?.reason == .noEntry)
        #expect(report.configurationCache?.outcome == nil)
        #expect(!report.lines.joined().contains("private"))
        let unconfirmed = try SupportingEvidenceReader.log("Reusing configuration cache.\nBUILD SUCCESSFUL")
        #expect(unconfirmed.configurationCache?.outcome == nil)
        #expect(unconfirmed.configurationCache?.reason == nil)
        for events in ["\(noEntry)\nConfiguration cache entry reused.", "Configuration cache entry stored.\nConfiguration cache entry reused."] {
            let cache = try #require(SupportingEvidenceReader.log("\(events)\nBUILD SUCCESSFUL").configurationCache)
            #expect(cache.conflicting)
            #expect(cache.outcome == nil)
            #expect(cache.reason == nil)
        }
        #expect(try SupportingEvidenceReader.junit("<testsuite/>").configurationCache == nil)
    }

    @Test func summarySurvivesTruncatedDisplay() throws {
        let failures = String(repeating: "> Task :test FAILED\n", count: 100)
        let report = try SupportingEvidenceReader.log("\(prefix)file 'private' has changed.\n\(failures)BUILD FAILED\nConfiguration cache entry stored.")
        #expect(report.lines.count == 80)
        #expect(report.configurationCache?.reason == .file)
        #expect(report.configurationCache?.outcome == .stored)
    }
}

@Suite("Gradle configuration probe", .enabled(if: ProcessInfo.processInfo.environment["GRADLELENS_PROBE"] != nil))
struct ConfigurationProbeTests {
    @Test func configurationIntervalsAndConsole() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["GRADLELENS_PROBE"])
        let reader = SupportingEvidenceReader()
        typealias Scenario = (name: String, outcome: ConfigurationCacheEvidence.Outcome?, reason: ConfigurationCacheEvidence.Reason?)
        let scenarios: [Scenario] = [
            ("first", .stored, .noEntry), ("reuse", .reused, nil),
            ("clean", .stored, .noEntry), ("restored", .reused, nil),
            ("input", .reused, nil), ("property", .stored, .property), ("property-reuse", .reused, nil),
            ("edited", .stored, .file), ("edited-reuse", .reused, nil),
            ("failed", .stored, .property), ("disabled", nil, nil)
        ]
        for (name, outcome, reason) in scenarios {
            let url = URL(filePath: path).appendingPathComponent("\(name).log")
            let evidence = try await reader.read(url)
            let cache = try #require(evidence.configurationCache)
            #expect(!cache.conflicting, "\(name)")
            #expect(cache.outcome == outcome, "\(name)")
            #expect(cache.reason == reason, "\(name)")
            let lines = try String(contentsOf: url, encoding: .utf8).components(separatedBy: .newlines)
            func samples(_ prefix: String) -> [String] {
                lines.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
            }
            let settings = samples("PROBE settingsNs=")
            let projects = samples("PROBE projectsNs=")
            let starts = samples("PROBE configuration=")
            if outcome == .reused {
                #expect(starts.isEmpty && settings.isEmpty && projects.isEmpty, "\(name)")
            } else {
                #expect(starts.count == 1 && starts.first?.hasSuffix("cacheActive=\(name != "disabled")") == true, "\(name)")
                #expect(settings.count == 1 && (Int64(settings[0]) ?? -1) >= 0, "\(name)")
                if name == "failed" {
                    #expect(projects.isEmpty)
                    #expect(lines.contains { $0.hasPrefix("BUILD FAILED") })
                } else {
                    #expect(projects.count == 1, "\(name)")
                    let elapsed = try #require(projects.first.flatMap(Int64.init))
                    #expect(elapsed >= 0)
                    if name == "edited" || name == "disabled" {
                        #expect(elapsed >= 240_000_000, "The 250 ms delay should be inside project evaluation")
                    }
                }
            }
            if name == "input" {
                #expect(lines.contains("> Task :catalog:render") && lines.contains("> Task :checkout:render"))
            }
            print("\(name) · settings \(settings.first ?? "unknown") · projects \(projects.first ?? "unknown") (ns)")
        }
    }
}
