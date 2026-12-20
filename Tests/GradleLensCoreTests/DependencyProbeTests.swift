import Foundation
import Testing
@testable import GradleLensCore

@Suite("Dependency failures in selected logs")
struct DependencyFailureTests {
    @Test func isolatesTheFailureSection() throws {
        let lines = """
        * What went wrong:
        > Could not resolve all dependencies for configuration 'private'.
           > Could not find private:library:1.0.
             Searched in the following locations:
               - https://private.example/repository
        BUILD FAILED in 2s
        """
        let evidence = try SupportingEvidenceReader.log(lines)
        #expect(evidence.dependencyFailure?.line == 2)
        #expect(evidence.dependencyFailure?.missingModuleLine == 3)
        #expect(!String(describing: evidence).contains("private"))
        let success = lines.replacingOccurrences(of: "BUILD FAILED", with: "BUILD SUCCESSFUL")
        #expect(try SupportingEvidenceReader.log(success).dependencyFailure == nil)
        let unrelated = lines.replacingOccurrences(of: "* What went wrong:", with: "Task output")
        #expect(try SupportingEvidenceReader.log(unrelated).dependencyFailure == nil)
    }

    @Test func avoidsGuessingWhyResolutionFailed() throws {
        let console = """
        * What went wrong:
        > Could not resolve all files for configuration ':app:compileClasspath'.
           > Could not get resource 'private'.
        * Try:
        > Could not find example.
          Searched in the following locations:
        BUILD FAILED
        """
        let evidence = try SupportingEvidenceReader.log(console)
        #expect(evidence.dependencyFailure?.line == 2)
        #expect(evidence.dependencyFailure?.missingModuleLine == nil)
        #expect(!evidence.lines.joined().contains("private"))
    }
}

@Suite("Gradle dependency probe", .enabled(if: ProcessInfo.processInfo.environment["GRADLELENS_DEPENDENCY_LAB"] != nil))
struct DependencyProbeTests {
    private struct Graph: Decodable {
        let configuration: String
        let edges: [Edge]
    }

    private struct Edge: Decodable, Hashable {
        let from: String
        let requested: String
        let selected: String?
        let conflict: Bool?
        let unresolved: Bool

        static func resolved(_ from: String, _ requested: String, selected: String? = nil, conflict: Bool = false) -> Self {
            Self(from: from, requested: requested, selected: selected ?? requested, conflict: conflict, unresolved: false)
        }
    }

    private func scenarios() -> [String: [String: [Edge]]] {
        let catalog = ":catalog:storeRuntime"
        let checkout = ":checkout:storeRuntime"
        let initial: [Edge] = [
            .resolved(":catalog", "lab:store:1.0"),
            .resolved("lab:store:1.0", "lab:shared:1.0")
        ]
        let updated: [Edge] = [
            .resolved(":catalog", "lab:store:2.0"),
            .resolved("lab:store:2.0", "lab:shared:2.0")
        ]
        let conflicting: [Edge] = [
            .resolved(":checkout", "lab:store:1.0"),
            .resolved(":checkout", "lab:shared:2.0", conflict: true),
            .resolved("lab:store:1.0", "lab:shared:1.0", selected: "lab:shared:2.0", conflict: true)
        ]
        return [
            "idle": [:],
            "empty": [":catalog:emptyRuntime": []],
            "metadata": [":catalog:metadataOnly": [.resolved(":catalog", "lab:descriptor:1.0")]],
            "single": [catalog: initial],
            "both": [catalog: initial, checkout: conflicting],
            "reuse": [:],
            "forced": [:],
            "uncached": [catalog: initial, checkout: conflicting],
            "changed": [catalog: updated, checkout: conflicting],
            "missing": [":catalog:brokenRuntime": [
                Edge(from: ":catalog", requested: "lab:missing:1.0", selected: nil, conflict: nil, unresolved: true)
            ]]
        ]
    }

    @Test func passiveObservation() throws {
        let path = try #require(ProcessInfo.processInfo.environment["GRADLELENS_DEPENDENCY_LAB"])
        let lab = URL(filePath: path)
        for (name, expected) in scenarios().sorted(by: { $0.key < $1.key }) {
            let control = try String(contentsOf: lab.appendingPathComponent("control/\(name).log"), encoding: .utf8)
            let observed = try String(contentsOf: lab.appendingPathComponent("observed/\(name).log"), encoding: .utf8)
            func rows(_ text: String, _ prefix: String) -> [String] {
                text.split(separator: "\n").filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }.sorted()
            }

            #expect(rows(control, "GRAPH ").isEmpty)
            #expect(rows(control, "RESOLVING ") == expected.keys.sorted(), "\(name) control")
            #expect(rows(observed, "RESOLVING ") == expected.keys.sorted(), "\(name) observed")
            #expect(rows(observed, "> Task ") == rows(control, "> Task "), "\(name) task results")
            #expect(rows(observed, "Configuration cache entry ") == rows(control, "Configuration cache entry "), "\(name) cache")
            if name == "reuse" || name == "forced" {
                #expect(observed.contains("Configuration cache entry reused."))
            }
            if name == "forced" { #expect(rows(observed, "> Task ") == [":catalog:collect", ":checkout:collect"]) }
            if name == "missing" {
                #expect(control.contains("Could not find lab:missing:1.0."))
                #expect(observed.contains("Could not find lab:missing:1.0."))
                for log in [control, observed] {
                    let evidence = try SupportingEvidenceReader.log(log)
                    let line = try #require(evidence.dependencyFailure?.missingModuleLine)
                    #expect(log.components(separatedBy: .newlines)[line - 1].contains("lab:missing:1.0"))
                    #expect(!evidence.lines.joined().contains("lab:missing"))
                }
            }
            let graphs = try rows(observed, "GRAPH ").map { row in
                #expect(!row.contains(path) && !row.contains("file:") && !row.contains("unusedRuntime"))
                return try JSONDecoder().decode(Graph.self, from: Data(row.utf8))
            }
            #expect(graphs.map(\.configuration).sorted() == expected.keys.sorted(), "\(name) coverage")
            for graph in graphs {
                let edges = try #require(expected[graph.configuration])
                #expect(graph.edges.count == edges.count && Set(graph.edges) == Set(edges), "\(name) · \(graph.configuration)")
            }
        }
    }
}
