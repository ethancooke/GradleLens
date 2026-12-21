import Foundation
import Testing
@testable import GradleLensCore

@Suite("Dependency graph comparison")
struct DependencyComparisonTests {
    private func makeDetail(
        projectID: String = "/repo/sample",
        coverage: EvidenceState? = nil,
        graphs: [ResolvedConfigurationGraph]?
    ) -> BuildDetail {
        var context = RunContext(basis: .span)
        if let coverage {
            context.coverage = EvidenceCoverage(dependencies: coverage)
        }
        let record = BuildRecord(
            projectID: projectID,
            startedAt: Date(timeIntervalSince1970: 1_700_000_000),
            duration: 1.5,
            outcome: .succeeded,
            requestedTasks: [":catalog:collect", ":checkout:collect"],
            context: context
        )
        let report = ProfileReport(
            sourcePath: "/tmp/report.json",
            startedAt: record.startedAt,
            requestedTasks: record.requestedTasks,
            summary: ProfileSummary(
                totalBuildTime: 1.5,
                startup: 0,
                settingsAndBuildSrc: 0,
                loadingProjects: 0,
                configuringProjects: 0.2,
                artifactTransforms: 0,
                taskExecution: 1.0
            ),
            configuration: [],
            dependencyResolution: [],
            artifactTransforms: [],
            projectTotals: [],
            tasks: [],
            dependencyGraphs: graphs
        )
        return BuildDetail(record: record, report: report)
    }

    @Test func tracesTransitiveUpgradeToChangedDirectDependency() {
        let baseline = makeDetail(
            coverage: .observed,
            graphs: [
                ResolvedConfigurationGraph(
                    configurationPath: ":catalog:runtimeClasspath",
                    edges: [
                        DependencyEdge(from: ":catalog", requested: "com.example:store:1.0", selected: "com.example:store:1.0"),
                        DependencyEdge(from: "com.example:store:1.0", requested: "com.example:shared:1.0", selected: "com.example:shared:1.0")
                    ]
                ),
                ResolvedConfigurationGraph(
                    configurationPath: ":checkout:runtimeClasspath",
                    edges: [
                        DependencyEdge(from: ":checkout", requested: "com.example:payments:1.0", selected: "com.example:payments:1.0"),
                        DependencyEdge(from: "com.example:payments:1.0", requested: "com.example:shared:1.0", selected: "com.example:shared:1.0")
                    ]
                )
            ]
        )

        let candidate = makeDetail(
            coverage: .observed,
            graphs: [
                ResolvedConfigurationGraph(
                    configurationPath: ":catalog:runtimeClasspath",
                    edges: [
                        DependencyEdge(from: ":catalog", requested: "com.example:store:2.0", selected: "com.example:store:2.0"),
                        DependencyEdge(
                            from: "com.example:store:2.0",
                            requested: "com.example:shared:2.0",
                            selected: "com.example:shared:2.0",
                            conflict: true,
                            selectionReasons: ["conflict resolution"]
                        )
                    ]
                ),
                ResolvedConfigurationGraph(
                    configurationPath: ":checkout:runtimeClasspath",
                    edges: [
                        DependencyEdge(from: ":checkout", requested: "com.example:payments:1.0", selected: "com.example:payments:1.0"),
                        DependencyEdge(from: "com.example:payments:1.0", requested: "com.example:shared:1.0", selected: "com.example:shared:1.0")
                    ]
                )
            ]
        )

        let diff = DependencyComparison.compare(baseline: baseline, candidate: candidate)
        #expect(diff.coverage == .comparable)
        #expect(diff.versionChangedCount == 2)
        #expect(diff.addedCount == 0)
        #expect(diff.removedCount == 0)
        #expect(diff.unobservedConfigurationCount == 0)

        let catalog = diff.configurations.first { $0.configurationPath == ":catalog:runtimeClasspath" }
        #expect(catalog?.status == .compared)
        #expect(catalog?.changes.count == 2)

        let storeChange = catalog?.changes.first { $0.moduleID == "com.example:store" }
        #expect(storeChange?.kind == .versionChanged)
        #expect(storeChange?.isDirect == true)
        #expect(storeChange?.baselineVersion == "1.0")
        #expect(storeChange?.candidateVersion == "2.0")
        #expect(storeChange?.introducedByDirectChange == nil)

        let sharedChange = catalog?.changes.first { $0.moduleID == "com.example:shared" }
        #expect(sharedChange?.kind == .versionChanged)
        #expect(sharedChange?.isDirect == false)
        #expect(sharedChange?.baselineVersion == "1.0")
        #expect(sharedChange?.candidateVersion == "2.0")
        #expect(sharedChange?.newConflict == true)
        #expect(sharedChange?.selectionReasons == ["conflict resolution"])
        #expect(sharedChange?.introducedByDirectChange == "com.example:store (1.0 → 2.0)")

        let checkout = diff.configurations.first { $0.configurationPath == ":checkout:runtimeClasspath" }
        #expect(checkout?.status == .compared)
        #expect(checkout?.changes.isEmpty == true)
    }

    @Test func detectsAdditionsRemovalsAndUnresolvedDependencies() {
        let baseline = [
            ResolvedConfigurationGraph(
                configurationPath: ":app:runtimeClasspath",
                edges: [
                    DependencyEdge(from: ":app", requested: "com.example:keep:1.0", selected: "com.example:keep:1.0"),
                    DependencyEdge(from: ":app", requested: "com.example:drop:1.0", selected: "com.example:drop:1.0"),
                    DependencyEdge(from: ":app", requested: "com.example:flaky:1.0", selected: "com.example:flaky:1.0")
                ]
            )
        ]

        let candidate = [
            ResolvedConfigurationGraph(
                configurationPath: ":app:runtimeClasspath",
                edges: [
                    DependencyEdge(from: ":app", requested: "com.example:keep:1.0", selected: "com.example:keep:1.0"),
                    DependencyEdge(from: ":app", requested: "com.example:added:2.1", selected: "com.example:added:2.1"),
                    DependencyEdge(from: ":app", requested: "com.example:flaky:1.0", selected: nil, unresolved: true)
                ]
            )
        ]

        let diff = DependencyComparison.compare(
            baselineGraphs: baseline,
            baselineCoverage: .observed,
            candidateGraphs: candidate,
            candidateCoverage: .observed
        )

        #expect(diff.coverage == .comparable)
        #expect(diff.addedCount == 1)
        #expect(diff.removedCount == 1)
        #expect(diff.versionChangedCount == 0)

        let added = diff.allChanges.first { $0.moduleID == "com.example:added" }
        #expect(added?.kind == .added)
        #expect(added?.candidateVersion == "2.1")
        #expect(added?.isDirect == true)

        let removed = diff.allChanges.first { $0.moduleID == "com.example:drop" }
        #expect(removed?.kind == .removed)
        #expect(removed?.baselineVersion == "1.0")
        #expect(removed?.isDirect == true)

        let unresolved = diff.allChanges.first { $0.moduleID == "com.example:flaky" }
        #expect(unresolved?.kind == .becameUnresolved)
        #expect(unresolved?.baselineVersion == "1.0")
        #expect(unresolved?.candidateVersion == "1.0")
    }

    @Test func missingGraphCoverageNeverProducesMassRemovalsOrAdditions() {
        let tenEdges = (1...10).map { i in
            DependencyEdge(from: ":catalog", requested: "com.example:lib\(i):1.0", selected: "com.example:lib\(i):1.0")
        }
        let observedCatalog = [
            ResolvedConfigurationGraph(configurationPath: ":catalog:runtimeClasspath", edges: tenEdges)
        ]

        let missingCandidate = DependencyComparison.compare(
            baseline: makeDetail(coverage: .observed, graphs: observedCatalog),
            candidate: makeDetail(coverage: .missing, graphs: nil)
        )
        #expect(missingCandidate.coverage == .missingOnCandidate)
        #expect(missingCandidate.allChanges.isEmpty)
        #expect(missingCandidate.removedCount == 0)
        #expect(missingCandidate.addedCount == 0)

        let missingBaseline = DependencyComparison.compare(
            baseline: makeDetail(coverage: .missing, graphs: nil),
            candidate: makeDetail(coverage: .observed, graphs: observedCatalog)
        )
        #expect(missingBaseline.coverage == .missingOnBaseline)
        #expect(missingBaseline.allChanges.isEmpty)
        #expect(missingBaseline.addedCount == 0)
        #expect(missingBaseline.removedCount == 0)

        let missingBoth = DependencyComparison.compare(
            baseline: makeDetail(coverage: .missing, graphs: nil),
            candidate: makeDetail(coverage: .disabled, graphs: nil)
        )
        #expect(missingBoth.coverage == .missingOnBoth)
        #expect(missingBoth.allChanges.isEmpty)

        let differentProjects = DependencyComparison.compare(
            baseline: makeDetail(projectID: "/repo/a", coverage: .observed, graphs: observedCatalog),
            candidate: makeDetail(projectID: "/repo/b", coverage: .observed, graphs: observedCatalog)
        )
        #expect(differentProjects.coverage == .differentProjects)
        #expect(differentProjects.allChanges.isEmpty)

        let checkoutEdges = (1...5).map { i in
            DependencyEdge(from: ":checkout", requested: "com.example:chk\(i):1.0", selected: "com.example:chk\(i):1.0")
        }
        let baselineWithTwoConfigs = [
            ResolvedConfigurationGraph(configurationPath: ":catalog:runtimeClasspath", edges: tenEdges),
            ResolvedConfigurationGraph(configurationPath: ":checkout:runtimeClasspath", edges: checkoutEdges)
        ]
        let partialConfigRun = DependencyComparison.compare(
            baselineGraphs: baselineWithTwoConfigs,
            baselineCoverage: .observed,
            candidateGraphs: observedCatalog,
            candidateCoverage: .observed
        )
        #expect(partialConfigRun.coverage == .comparable)
        #expect(partialConfigRun.allChanges.isEmpty)
        #expect(partialConfigRun.removedCount == 0)
        #expect(partialConfigRun.unobservedConfigurationCount == 1)
        let checkout = partialConfigRun.configurations.first { $0.configurationPath == ":checkout:runtimeClasspath" }
        #expect(checkout?.status == .onlyObservedInBaseline)
        #expect(checkout?.changes.isEmpty == true)
    }

    @Test func observedEmptyGraphIsComparableAgainstSingleDependency() {
        let emptyGraph = [
            ResolvedConfigurationGraph(configurationPath: ":app:runtimeClasspath", edges: [])
        ]
        let oneDepGraph = [
            ResolvedConfigurationGraph(
                configurationPath: ":app:runtimeClasspath",
                edges: [
                    DependencyEdge(from: ":app", requested: "com.example:solo:1.0", selected: "com.example:solo:1.0")
                ]
            )
        ]

        let addedDiff = DependencyComparison.compare(
            baselineGraphs: emptyGraph,
            baselineCoverage: .empty,
            candidateGraphs: oneDepGraph,
            candidateCoverage: .observed
        )
        #expect(addedDiff.coverage == .comparable)
        #expect(addedDiff.addedCount == 1)
        #expect(addedDiff.removedCount == 0)
        #expect(addedDiff.allChanges.first?.moduleID == "com.example:solo")
        #expect(addedDiff.allChanges.first?.kind == .added)

        let removedDiff = DependencyComparison.compare(
            baselineGraphs: oneDepGraph,
            baselineCoverage: .observed,
            candidateGraphs: emptyGraph,
            candidateCoverage: .empty
        )
        #expect(removedDiff.coverage == .comparable)
        #expect(removedDiff.removedCount == 1)
        #expect(removedDiff.addedCount == 0)
        #expect(removedDiff.allChanges.first?.moduleID == "com.example:solo")
        #expect(removedDiff.allChanges.first?.kind == .removed)
    }
}
