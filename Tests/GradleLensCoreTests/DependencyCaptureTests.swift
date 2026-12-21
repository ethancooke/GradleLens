import Foundation
import Testing
@testable import GradleLensCore

@Suite("Optional dependency graph capture (5.1)")
struct DependencyCaptureTests {
    private static func makeV2Report(
        outcome: String = "succeeded",
        partial: Bool = false,
        tasks: String = #"[{"path":":catalog:collect","result":"executed","startMs":1787000001000,"endMs":1787000002000,"incremental":false,"reasons":[],"changedInputs":[]}]"#,
        dependencyCaptureEnabled: Bool? = nil,
        dependencyGraphsFragment: String? = nil,
        dependenciesPartial: Bool? = nil
    ) -> Data {
        var extra = ""
        if let dependencyCaptureEnabled {
            extra += ",\n  \"dependencyCaptureEnabled\": \(dependencyCaptureEnabled)"
        }
        if let dependencyGraphsFragment {
            extra += ",\n  \"dependencyGraphs\": \(dependencyGraphsFragment)"
        }
        if let dependenciesPartial {
            extra += ",\n  \"dependenciesPartial\": \(dependenciesPartial)"
        }
        return Data("""
        {
          "schemaVersion": 2,
          "collectorVersion": "0.4.0",
          "id": "\(UUID().uuidString.lowercased())",
          "observedMs": 1787000003000,
          "outcome": "\(outcome)",
          "failure": \(outcome == "failed" ? "\"GradleException\"" : "null"),
          "partial": \(partial),
          "scriptFailed": false,
          "requests": ["collect"],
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

    @Test("Decodes observed graphs with conflicts, selection reasons, and filters unallowlisted reasons")
    func decodesObservedGraphWithConflictsAndReasons() throws {
        let graphsJSON = """
        [
          {
            "configuration": ":checkout:storeRuntime",
            "phase": "execution",
            "edges": [
              {
                "from": ":checkout",
                "requested": "lab:store:1.0",
                "selected": "lab:store:1.0",
                "conflict": false,
                "unresolved": false,
                "selectionReasons": ["Requested", "SECRET_FREEFORM_URL"]
              },
              {
                "from": "lab:store:1.0",
                "requested": "lab:shared:1.0",
                "selected": "lab:shared:2.0",
                "conflict": true,
                "unresolved": false,
                "selectionReasons": ["Conflict resolution", "Forced", "Selected by rule", "Constraint"]
              }
            ]
          }
        ]
        """
        let data = Self.makeV2Report(
            dependencyCaptureEnabled: true,
            dependencyGraphsFragment: graphsJSON
        )
        let detail = try EventParser().parse(data, path: "scan.json", project: "p")
        #expect(detail.record.context.coverage?.dependencies == .observed)
        let graphs = try #require(detail.report?.dependencyGraphs)
        #expect(graphs.count == 1)
        let graph = graphs[0]
        #expect(graph.configurationPath == ":checkout:storeRuntime")
        #expect(graph.phase == .execution)
        #expect(graph.conflictCount == 1)
        #expect(graph.unresolvedCount == 0)
        #expect(graph.edges[0].selectionReasons == ["Requested"])
        #expect(graph.edges[1].requested == "lab:shared:1.0")
        #expect(graph.edges[1].selected == "lab:shared:2.0")
        #expect(graph.edges[1].conflict)
        #expect(graph.edges[1].selectionReasons == ["Conflict resolution", "Forced", "Selected by rule", "Constraint"])
    }

    @Test("Decodes unresolved dependency edges cleanly")
    func decodesUnresolvedEdge() throws {
        let graphsJSON = """
        [
          {
            "configuration": ":catalog:brokenRuntime",
            "phase": "configuration",
            "edges": [
              {
                "from": ":catalog",
                "requested": "lab:missing:1.0",
                "selected": null,
                "conflict": false,
                "unresolved": true,
                "selectionReasons": []
              }
            ]
          }
        ]
        """
        let data = Self.makeV2Report(
            outcome: "failed",
            dependencyCaptureEnabled: true,
            dependencyGraphsFragment: graphsJSON
        )
        let detail = try EventParser().parse(data, path: "scan.json", project: "p")
        #expect(detail.record.context.coverage?.dependencies == .observed)
        let graph = try #require(detail.report?.dependencyGraphs?.first)
        #expect(graph.phase == .configuration)
        #expect(graph.unresolvedCount == 1)
        #expect(graph.edges[0].selected == nil)
        #expect(graph.edges[0].unresolved)
    }

    @Test("Distinguishes observed empty graph, CC-reuse missing, disabled, and pre-5.1 reports")
    func distinguishesEmptyMissingAndDisabled() throws {
        // Observed empty graph (e.g. :catalog:emptyRuntime resolved with zero edges).
        let emptyGraphJSON = #"[{"configuration":":catalog:emptyRuntime","phase":"configuration","edges":[]}]"#
        let emptyDetail = try EventParser().parse(
            Self.makeV2Report(dependencyCaptureEnabled: true, dependencyGraphsFragment: emptyGraphJSON),
            path: "empty.json",
            project: "p"
        )
        #expect(emptyDetail.record.context.coverage?.dependencies == .empty)
        #expect(emptyDetail.report?.dependencyGraphs?.count == 1)
        #expect(emptyDetail.report?.dependencyGraphs?.first?.edges == [])

        // Configuration-cache reuse: capture enabled, zero callbacks fired -> null -> .missing.
        let reusedDetail = try EventParser().parse(
            Self.makeV2Report(dependencyCaptureEnabled: true, dependencyGraphsFragment: "null"),
            path: "reuse.json",
            project: "p"
        )
        #expect(reusedDetail.record.context.coverage?.dependencies == .missing)
        #expect(reusedDetail.report?.dependencyGraphs == nil)

        // Capture disabled -> .disabled.
        let disabledDetail = try EventParser().parse(
            Self.makeV2Report(dependencyCaptureEnabled: false, dependencyGraphsFragment: "null"),
            path: "disabled.json",
            project: "p"
        )
        #expect(disabledDetail.record.context.coverage?.dependencies == .disabled)
        #expect(disabledDetail.report?.dependencyGraphs == nil)

        // Pre-5.1 report omitting all dependency fields -> .missing.
        let legacyDetail = try EventParser().parse(
            Self.makeV2Report(),
            path: "pre51.json",
            project: "p"
        )
        #expect(legacyDetail.record.context.coverage?.dependencies == .missing)
        #expect(legacyDetail.report?.dependencyGraphs == nil)
    }

    @Test("Surfaces partial dependency coverage when dependenciesPartial or event.partial is set")
    func surfacesPartialCoverage() throws {
        let oneGraph = #"[{"configuration":":a:rt","phase":"execution","edges":[{"from":":a","requested":"g:m:1.0","selected":"g:m:1.0","conflict":false,"unresolved":false,"selectionReasons":["Requested"]}]}]"#
        let partialDeps = try EventParser().parse(
            Self.makeV2Report(
                dependencyCaptureEnabled: true,
                dependencyGraphsFragment: oneGraph,
                dependenciesPartial: true
            ),
            path: "partial.json",
            project: "p"
        )
        #expect(partialDeps.record.context.coverage?.dependencies == .partial)
        #expect(partialDeps.record.context.coverage?.tasks == .observed)

        let partialEvent = try EventParser().parse(
            Self.makeV2Report(
                partial: true,
                dependencyCaptureEnabled: true,
                dependencyGraphsFragment: oneGraph
            ),
            path: "event-partial.json",
            project: "p"
        )
        #expect(partialEvent.record.context.coverage?.dependencies == .partial)
    }

    @Test("Rejects invalid or unbounded dependency graph payloads")
    func rejectsInvalidAndOversizedPayloads() throws {
        let invalidPayloads = [
            #"[{"configuration":"","phase":"execution","edges":[]}]"#,
            #"[{"configuration":":a:rt","phase":"execution","edges":[{"from":"","requested":"g:m:1.0","selected":null}]}]"#,
            #"[{"configuration":":a:rt","phase":"execution","edges":[{"from":":a","requested":"","selected":null}]}]"#,
        ]
        for payload in invalidPayloads {
            #expect(throws: GradleLensError.self) {
                try EventParser().parse(
                    Self.makeV2Report(dependencyCaptureEnabled: true, dependencyGraphsFragment: payload),
                    path: "bad.json",
                    project: "p"
                )
            }
        }

        // > 256 configurations.
        let tooManyConfigs = "[" + (0...256).map { i in
            #"{"configuration":":p\#(i):rt","phase":"execution","edges":[]}"#
        }.joined(separator: ",") + "]"
        #expect(throws: GradleLensError.self) {
            try EventParser().parse(
                Self.makeV2Report(dependencyCaptureEnabled: true, dependencyGraphsFragment: tooManyConfigs),
                path: "too-many-configs.json",
                project: "p"
            )
        }

        // > 20,000 total edges.
        let edge = #"{"from":":a","requested":"g:m:1.0","selected":"g:m:1.0"}"#
        let tooManyEdges = #"[{"configuration":":a:rt","phase":"execution","edges":["#
            + Array(repeating: edge, count: 20_001).joined(separator: ",") + "]}]"
        #expect(throws: GradleLensError.self) {
            try EventParser().parse(
                Self.makeV2Report(dependencyCaptureEnabled: true, dependencyGraphsFragment: tooManyEdges),
                path: "too-many-edges.json",
                project: "p"
            )
        }
    }

    @Test("Real Gradle DependencyLab capture verifies all 6 scenarios through BuildIndexer and BuildHistoryStore")
    func realGradleDependencyCaptureLab() async throws {
        let env = ProcessInfo.processInfo.environment
        let requireLab = env["GRADLELENS_REQUIRE_LAB"] == "1"
        let labPath = env["GRADLELENS_DEP_CAPTURE_LAB"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !labPath.isEmpty else {
            if requireLab {
                Issue.record("GRADLELENS_REQUIRE_LAB=1 requires GRADLELENS_DEP_CAPTURE_LAB to be set to an existing directory.")
            }
            return
        }
        var labIsDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: labPath, isDirectory: &labIsDir), labIsDir.boolValue else {
            Issue.record("GRADLELENS_DEP_CAPTURE_LAB does not point to an existing directory: \(labPath)")
            return
        }
        let lab = URL(fileURLWithPath: labPath, isDirectory: true)
        let scenarios = ["disabled", "empty", "both", "reuse", "changed", "missing"]
        var indexed: [String: BuildDetail] = [:]

        for name in scenarios {
            let scenarioRoot = lab.appendingPathComponent("scenarios/\(name)", isDirectory: true)
            var scenarioIsDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: scenarioRoot.path, isDirectory: &scenarioIsDir), scenarioIsDir.boolValue else {
                Issue.record("Missing scenario directory: \(name)")
                continue
            }
            let store = try BuildHistoryStore.inMemory()
            let project = GradleProject(rootPath: scenarioRoot.path, name: "DependencyLab-\(name)", lastOpenedAt: .now, source: .manual)
            try await store.upsertProject(project)
            let (result, _) = try await BuildIndexer().index(project: project, store: store)
            #expect(result.imported == 1, "scenario \(name): expected 1 imported run, got \(result)")
            #expect(result.issues.isEmpty, "scenario \(name): unexpected issues \(result.issues)")
            let builds = try await store.builds(forProjectID: project.id)
            #expect(builds.count == 1)
            indexed[name] = try await store.detail(for: builds[0])
        }

        // 1. disabled: no GRADLELENS_CAPTURE_DEPS -> .disabled, nil graphs.
        let disabled = try #require(indexed["disabled"])
        #expect(disabled.record.outcome == .succeeded)
        #expect(disabled.record.context.coverage?.dependencies == .disabled)
        #expect(disabled.report?.dependencyGraphs == nil)

        // 2. empty: :catalog:emptyRuntime resolved with 0 edges -> .empty, distinct from .missing.
        let empty = try #require(indexed["empty"])
        #expect(empty.record.outcome == .succeeded)
        #expect(empty.record.context.coverage?.dependencies == .empty)
        let emptyGraphs = try #require(empty.report?.dependencyGraphs)
        let emptyRuntime = try #require(emptyGraphs.first { $0.configurationPath == ":catalog:emptyRuntime" })
        #expect(emptyRuntime.edges.isEmpty)
        #expect(emptyRuntime.phase == .configuration)

        // 3. both: catalog resolves shared:1.0, checkout resolves shared:2.0 with conflict.
        let both = try #require(indexed["both"])
        #expect(both.record.outcome == .succeeded)
        #expect(both.record.context.coverage?.dependencies == .observed)
        let bothGraphs = try #require(both.report?.dependencyGraphs)
        let catalogBoth = try #require(bothGraphs.first { $0.configurationPath == ":catalog:storeRuntime" })
        #expect(catalogBoth.edges.contains { $0.from == "lab:store:1.0" && $0.requested == "lab:shared:1.0" && $0.selected == "lab:shared:1.0" && !$0.conflict })
        let checkoutBoth = try #require(bothGraphs.first { $0.configurationPath == ":checkout:storeRuntime" })
        #expect(checkoutBoth.edges.contains { $0.from == "lab:store:1.0" && $0.requested == "lab:shared:1.0" && $0.selected == "lab:shared:2.0" && $0.conflict && $0.selectionReasons.contains("Conflict resolution") })
        #expect(bothGraphs.allSatisfy { !$0.configurationPath.hasSuffix(":unusedRuntime") })

        // 4. reuse: configuration cache reused -> zero callbacks -> .missing (distinct from .empty!).
        let reuse = try #require(indexed["reuse"])
        #expect(reuse.record.outcome == .succeeded)
        #expect(reuse.record.context.coverage?.dependencies == .missing)
        #expect(reuse.report?.dependencyGraphs == nil)
        let reuseLog = try String(contentsOf: lab.appendingPathComponent("scenarios/reuse/gradle.log"), encoding: .utf8)
        #expect(reuseLog.contains("Reusing configuration cache"))

        // 5. changed: catalog upgraded to store:2.0 -> shared:2.0.
        let changed = try #require(indexed["changed"])
        #expect(changed.record.outcome == .succeeded)
        #expect(changed.record.context.coverage?.dependencies == .observed)
        let changedGraphs = try #require(changed.report?.dependencyGraphs)
        let catalogChanged = try #require(changedGraphs.first { $0.configurationPath == ":catalog:storeRuntime" })
        #expect(catalogChanged.edges.contains { $0.from == ":catalog" && $0.requested == "lab:store:2.0" && $0.selected == "lab:store:2.0" })
        #expect(catalogChanged.edges.contains { $0.from == "lab:store:2.0" && $0.requested == "lab:shared:2.0" && $0.selected == "lab:shared:2.0" })

        // 6. missing: build fails (exit 1) AND captures unresolved lab:missing:1.0 edge.
        let missing = try #require(indexed["missing"])
        #expect(missing.record.outcome == .failed)
        #expect(missing.record.context.coverage?.dependencies == .observed)
        let missingGraphs = try #require(missing.report?.dependencyGraphs)
        let brokenGraph = try #require(missingGraphs.first { $0.configurationPath == ":catalog:brokenRuntime" })
        #expect(brokenGraph.edges.contains { $0.requested == "lab:missing:1.0" && $0.selected == nil && $0.unresolved })
    }
}
