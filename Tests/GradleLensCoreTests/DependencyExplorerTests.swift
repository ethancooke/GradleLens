import Foundation
import Testing
@testable import GradleLensCore

@Suite("Dependency path explorer")
struct DependencyExplorerTests {
    @Test func findsAllMultiplePathsToSameComponent() throws {
        let graph = ResolvedConfigurationGraph(
            configurationPath: ":checkout:runtimeClasspath",
            edges: [
                DependencyEdge(
                    from: ":checkout",
                    requested: "com.example:shared:2.0",
                    selected: "com.example:shared:2.0",
                    conflict: true,
                    selectionReasons: ["requested", "conflict resolution"]
                ),
                DependencyEdge(
                    from: ":checkout",
                    requested: "com.example:store:1.0",
                    selected: "com.example:store:1.0",
                    selectionReasons: ["requested"]
                ),
                DependencyEdge(
                    from: "com.example:store:1.0",
                    requested: "com.example:shared:1.0",
                    selected: "com.example:shared:2.0",
                    conflict: true,
                    selectionReasons: ["conflict resolution"]
                ),
                DependencyEdge(
                    from: ":checkout",
                    requested: "com.example:metrics:1.0",
                    selected: "com.example:metrics:1.0",
                    selectionReasons: ["requested"]
                ),
                DependencyEdge(
                    from: "com.example:metrics:1.0",
                    requested: "com.example:helper:1.0",
                    selected: "com.example:helper:1.0",
                    selectionReasons: ["requested"]
                ),
                DependencyEdge(
                    from: "com.example:helper:1.0",
                    requested: "com.example:shared:1.0",
                    selected: "com.example:shared:2.0",
                    conflict: true,
                    selectionReasons: ["BY_CONFLICT_RESOLUTION", "https://private.example/secret"]
                ),
            ],
            phase: .configuration
        )

        let state = DependencyExplorerState(graphs: [graph], coverage: .observed)
        let paths = state.paths(to: "com.example:shared")

        #expect(paths.count == 3)
        #expect(paths.map(\.depth) == [1, 2, 3])
        #expect(paths[0].isDirect)
        #expect(!paths[1].isDirect)
        #expect(!paths[2].isDirect)
        #expect(paths.allSatisfy { $0.hasConflict })
        #expect(paths[0].formattedChain == ":checkout → com.example:shared:2.0")
        #expect(paths[1].formattedChain == ":checkout → com.example:store:1.0 → com.example:shared:2.0 (requested 1.0)")
        #expect(
            paths[2].formattedChain
                == ":checkout → com.example:metrics:1.0 → com.example:helper:1.0 → com.example:shared:2.0 (requested 1.0)"
        )

        let shared = try #require(state.components.first { $0.moduleID == "com.example:shared" })
        #expect(shared.selectedVersions == ["2.0"])
        #expect(shared.requestedVersions == ["1.0", "2.0"])
        #expect(shared.hasConflicts)
        #expect(!shared.hasUnresolved)
        #expect(shared.selectionReasons.contains("conflict resolution"))
        #expect(shared.selectionReasons.contains("by conflict resolution"))
        #expect(shared.selectionReasons.contains("requested"))
        #expect(!shared.selectionReasons.contains(where: { $0.contains("private.example") }))
        #expect(state.components.first?.moduleID == "com.example:shared")
    }

    @Test func supportsMultiModuleSearchAndScopedFiltering() throws {
        let catalog = ResolvedConfigurationGraph(
            configurationPath: ":catalog:storeRuntime",
            edges: [
                DependencyEdge(from: ":catalog", requested: "com.example:store:1.0", selected: "com.example:store:1.0"),
                DependencyEdge(from: "com.example:store:1.0", requested: "com.example:shared:1.0", selected: "com.example:shared:1.0"),
            ]
        )
        let checkout = ResolvedConfigurationGraph(
            configurationPath: ":checkout:storeRuntime",
            edges: [
                DependencyEdge(from: ":checkout", requested: "com.example:store:1.0", selected: "com.example:store:1.0"),
                DependencyEdge(
                    from: ":checkout",
                    requested: "com.example:shared:2.0",
                    selected: "com.example:shared:2.0",
                    conflict: true,
                    selectionReasons: ["conflict resolution"]
                ),
                DependencyEdge(
                    from: "com.example:store:1.0",
                    requested: "com.example:shared:1.0",
                    selected: "com.example:shared:2.0",
                    conflict: true,
                    selectionReasons: ["conflict resolution"]
                ),
            ]
        )

        let state = DependencyExplorerState(graphs: [catalog, checkout])
        #expect(state.modules == [":catalog", ":checkout"])
        #expect(state.configurations == [":catalog:storeRuntime", ":checkout:storeRuntime"])

        let results = state.search(using: DependencyExplorerFilter(searchText: "shared"))
        #expect(results.count == 1)
        let shared = try #require(results.first)
        #expect(shared.requestingModules == [":catalog", ":checkout"])
        #expect(shared.selectedVersions == ["1.0", "2.0"])
        #expect(shared.paths.count == 3)

        let catalogOnly = state.search(
            using: DependencyExplorerFilter(searchText: "shared", moduleFilter: ":catalog")
        )
        #expect(catalogOnly.count == 1)
        let catalogPaths = catalogOnly[0].filteredPaths(
            using: DependencyExplorerFilter(moduleFilter: ":catalog")
        )
        #expect(catalogPaths.count == 1)
        #expect(catalogPaths[0].modulePath == ":catalog")

        let catalogConflicts = state.search(
            using: DependencyExplorerFilter(moduleFilter: ":catalog", conflictsOnly: true)
        )
        #expect(catalogConflicts.isEmpty)

        let checkoutConflicts = state.search(
            using: DependencyExplorerFilter(configurationFilter: ":checkout:storeRuntime", conflictsOnly: true)
        )
        #expect(checkoutConflicts.map(\.moduleID) == ["com.example:shared"])

        let coordinatePaths = state.paths(to: "com.example:shared:2.0")
        #expect(coordinatePaths.count == 2)
        #expect(coordinatePaths.allSatisfy { $0.modulePath == ":checkout" })
    }

    @Test func surfacesUnresolvedDependenciesAndTracesPath() throws {
        let broken = ResolvedConfigurationGraph(
            configurationPath: ":catalog:brokenRuntime",
            edges: [
                DependencyEdge(
                    from: ":catalog",
                    requested: "com.example:wrapper:1.0",
                    selected: "com.example:wrapper:1.0"
                ),
                DependencyEdge(
                    from: "com.example:wrapper:1.0",
                    requested: "com.example:missing:1.0",
                    selected: nil,
                    unresolved: true
                ),
            ]
        )

        let state = DependencyExplorerState(graphs: [broken])
        #expect(state.totalUnresolvedCount == 1)

        let unresolved = state.search(using: DependencyExplorerFilter(unresolvedOnly: true))
        #expect(unresolved.map(\.moduleID) == ["com.example:missing"])

        let missing = try #require(unresolved.first)
        #expect(missing.hasUnresolved)
        #expect(missing.selectedVersions.isEmpty)
        #expect(missing.requestedVersions == ["1.0"])

        let paths = state.paths(to: "com.example:missing")
        #expect(paths.count == 1)
        #expect(paths[0].isUnresolved)
        #expect(paths[0].depth == 2)
        #expect(paths[0].formattedChain == ":catalog → com.example:wrapper:1.0 → com.example:missing:1.0 (unresolved)")
    }

    @Test func handlesCyclicGraphsWithoutInfiniteRecursion() {
        let rootedCycle = ResolvedConfigurationGraph(
            configurationPath: ":app:runtimeClasspath",
            edges: [
                DependencyEdge(from: ":app", requested: "com.example:a:1.0", selected: "com.example:a:1.0"),
                DependencyEdge(from: "com.example:a:1.0", requested: "com.example:b:1.0", selected: "com.example:b:1.0"),
                DependencyEdge(from: "com.example:b:1.0", requested: "com.example:a:1.0", selected: "com.example:a:1.0"),
                DependencyEdge(from: "com.example:a:1.0", requested: "com.example:target:1.0", selected: "com.example:target:1.0"),
            ]
        )

        let state = DependencyExplorerState(graphs: [rootedCycle])
        let paths = state.paths(to: "com.example:target")
        #expect(paths.count == 1)
        #expect(paths[0].formattedChain == ":app → com.example:a:1.0 → com.example:target:1.0")

        let pureCycle = ResolvedConfigurationGraph(
            configurationPath: ":lib:runtimeClasspath",
            edges: [
                DependencyEdge(from: "com.example:a:1.0", requested: "com.example:b:1.0", selected: "com.example:b:1.0"),
                DependencyEdge(from: "com.example:b:1.0", requested: "com.example:a:1.0", selected: "com.example:a:1.0"),
                DependencyEdge(from: "com.example:a:1.0", requested: "com.example:target:1.0", selected: "com.example:target:1.0"),
            ]
        )

        let pureState = DependencyExplorerState(graphs: [pureCycle])
        let purePaths = pureState.paths(to: "com.example:target")
        #expect(!purePaths.isEmpty)
        for path in purePaths {
            let nodes = [path.steps[0].from] + path.steps.compactMap(\.selected)
            #expect(Set(nodes).count == nodes.count)
        }
    }

    @Test func distinguishesEmptyObservedGraphFromMissingAndDisabledCoverage() {
        let missing = DependencyExplorerState(graphs: [], coverage: .missing)
        let disabled = DependencyExplorerState(graphs: [], coverage: .disabled)
        let partial = DependencyExplorerState(graphs: [], coverage: .partial)
        let emptyGraph = DependencyExplorerState(
            graphs: [ResolvedConfigurationGraph(configurationPath: ":catalog:emptyRuntime", edges: [])],
            coverage: .empty
        )

        #expect(missing.coverage == .missing)
        #expect(!missing.coverage.isObserved)
        #expect(missing.components.isEmpty)
        #expect(missing.configurationCount == 0)

        #expect(disabled.coverage == .disabled)
        #expect(!disabled.coverage.isObserved)
        #expect(disabled.components.isEmpty)

        #expect(partial.coverage == .partial)
        #expect(!partial.coverage.isObserved)

        #expect(emptyGraph.coverage == .empty)
        #expect(emptyGraph.coverage.isObserved)
        #expect(emptyGraph.components.isEmpty)
        #expect(emptyGraph.configurationCount == 1)
        #expect(emptyGraph.totalConflictCount == 0)
        #expect(emptyGraph.totalUnresolvedCount == 0)
    }

    @Test func capsPathExplosionInWideDiamondGraph() {
        var edges: [DependencyEdge] = []
        let stages = 8
        for stage in 0..<stages {
            let leftSources = stage == 0 ? [":app"] : ["com.example:l\(stage - 1)a:1.0", "com.example:l\(stage - 1)b:1.0"]
            let targets = ["com.example:l\(stage)a:1.0", "com.example:l\(stage)b:1.0"]
            for source in leftSources {
                for target in targets {
                    edges.append(DependencyEdge(from: source, requested: target, selected: target))
                }
            }
        }
        edges.append(
            DependencyEdge(
                from: "com.example:l\(stages - 1)a:1.0",
                requested: "com.example:leaf:1.0",
                selected: "com.example:leaf:1.0"
            )
        )
        edges.append(
            DependencyEdge(
                from: "com.example:l\(stages - 1)b:1.0",
                requested: "com.example:leaf:1.0",
                selected: "com.example:leaf:1.0"
            )
        )

        let state = DependencyExplorerState(
            graphs: [ResolvedConfigurationGraph(configurationPath: ":app:runtimeClasspath", edges: edges)]
        )
        let leaf = state.components.first { $0.moduleID == "com.example:leaf" }
        #expect(leaf?.paths.count == DependencyExplorerState.maxPathsPerConfiguration)
        #expect(leaf?.pathsTruncated == true)
    }
}
