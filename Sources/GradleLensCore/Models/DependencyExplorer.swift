import Foundation

public struct DependencyPathStep: Hashable, Sendable {
    public let from: String
    public let requested: String
    public let selected: String?
    public let conflict: Bool
    public let unresolved: Bool
    public let selectionReasons: [String]

    public init(
        from: String,
        requested: String,
        selected: String?,
        conflict: Bool = false,
        unresolved: Bool = false,
        selectionReasons: [String] = []
    ) {
        self.from = from
        self.requested = requested
        self.selected = unresolved ? nil : selected
        self.conflict = conflict
        self.unresolved = unresolved || selected == nil
        self.selectionReasons = DependencySelectionReasonPolicy.sanitized(selectionReasons)
    }

    public init(edge: DependencyEdge) {
        self.init(
            from: edge.from,
            requested: edge.requested,
            selected: edge.selected,
            conflict: edge.conflict,
            unresolved: edge.unresolved,
            selectionReasons: edge.selectionReasons
        )
    }

    public var requestedModule: String {
        DependencyEdge.moduleIdentifier(from: requested)
    }

    public var requestedVersion: String? {
        DependencyEdge.versionComponent(from: requested)
    }

    public var selectedModule: String? {
        selected.map(DependencyEdge.moduleIdentifier(from:))
    }

    public var selectedVersion: String? {
        selected.flatMap(DependencyEdge.versionComponent(from:))
    }
}

public enum DependencySelectionReasonPolicy {
    public static let allowedReasons: Set<String> = [
        "requested",
        "conflict",
        "conflict resolution",
        "by conflict resolution",
        "forced",
        "selected by rule",
        "selection rule",
        "constraint",
        "by constraint",
        "dependency constraint",
        "composite build substitution",
        "substitution",
        "substituted",
        "by ancestor",
        "rejection",
        "rejected",
        "root",
        "platform",
        "by platform",
        "strictly",
        "aligned",
        "version alignment",
        "unknown",
    ]

    public static func sanitizedReason(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 64 else { return nil }
        if trimmed.contains("://")
            || trimmed.contains("@")
            || trimmed.contains("/")
            || trimmed.contains("\\")
            || trimmed.contains("?")
            || trimmed.contains("#")
        {
            return nil
        }
        let normalized = trimmed
            .replacingOccurrences(of: "_", with: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .lowercased()
        guard allowedReasons.contains(normalized) else { return nil }
        return normalized
    }

    public static func sanitized(_ reasons: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for raw in reasons {
            guard let clean = sanitizedReason(raw), seen.insert(clean).inserted else { continue }
            result.append(clean)
        }
        return result.sorted()
    }
}

public struct DependencyPath: Identifiable, Hashable, Sendable {
    public let id: String
    public let configurationPath: String
    public let modulePath: String
    public let configurationName: String
    public let steps: [DependencyPathStep]

    public init(
        configurationPath: String,
        modulePath: String,
        configurationName: String,
        steps: [DependencyPathStep]
    ) {
        self.configurationPath = configurationPath
        self.modulePath = modulePath
        self.configurationName = configurationName
        self.steps = steps
        let stepKey = steps
            .map { "\($0.from)->\($0.requested)->\($0.selected ?? "UNRESOLVED")" }
            .joined(separator: "|")
        self.id = "\(configurationPath)::\(stepKey)"
    }

    public var depth: Int { steps.count }
    public var isDirect: Bool { steps.count == 1 }
    public var hasConflict: Bool { steps.contains(where: \.conflict) }
    public var isUnresolved: Bool { steps.contains(where: \.unresolved) }

    public var selectionReasons: [String] {
        guard let last = steps.last else { return [] }
        return last.selectionReasons
    }

    public var formattedChain: String {
        guard let first = steps.first else { return modulePath }
        var segments: [String] = [first.from]
        for step in steps {
            if step.unresolved {
                segments.append("\(step.requested) (unresolved)")
            } else if let selected = step.selected {
                if selected != step.requested {
                    if DependencyEdge.moduleIdentifier(from: selected) == step.requestedModule,
                        let requestedVersion = step.requestedVersion
                    {
                        segments.append("\(selected) (requested \(requestedVersion))")
                    } else {
                        segments.append("\(selected) (requested \(step.requested))")
                    }
                } else {
                    segments.append(selected)
                }
            } else {
                segments.append("\(step.requested) (unresolved)")
            }
        }
        return segments.joined(separator: " \u{2192} ")
    }
}

public struct DependencyComponentSummary: Identifiable, Hashable, Sendable {
    public let id: String
    public let moduleID: String
    public let selectedVersions: [String]
    public let requestedVersions: [String]
    public let configurations: [String]
    public let requestingModules: [String]
    public let hasConflicts: Bool
    public let hasUnresolved: Bool
    public let selectionReasons: [String]
    public let paths: [DependencyPath]
    public let pathsTruncated: Bool

    public init(
        moduleID: String,
        selectedVersions: [String],
        requestedVersions: [String],
        configurations: [String],
        requestingModules: [String],
        hasConflicts: Bool,
        hasUnresolved: Bool,
        selectionReasons: [String],
        paths: [DependencyPath],
        pathsTruncated: Bool = false
    ) {
        self.id = moduleID
        self.moduleID = moduleID
        self.selectedVersions = selectedVersions
        self.requestedVersions = requestedVersions
        self.configurations = configurations
        self.requestingModules = requestingModules
        self.hasConflicts = hasConflicts
        self.hasUnresolved = hasUnresolved
        self.selectionReasons = selectionReasons
        self.paths = paths
        self.pathsTruncated = pathsTruncated
    }

    public func filteredPaths(using filter: DependencyExplorerFilter) -> [DependencyPath] {
        paths.filter { path in
            if let moduleFilter = filter.moduleFilter, path.modulePath != moduleFilter {
                return false
            }
            if let configurationFilter = filter.configurationFilter, path.configurationPath != configurationFilter {
                return false
            }
            if filter.conflictsOnly && !path.hasConflict {
                return false
            }
            if filter.unresolvedOnly && !path.isUnresolved {
                return false
            }
            return true
        }
    }
}

public struct DependencyExplorerFilter: Hashable, Sendable {
    public var searchText: String
    public var moduleFilter: String?
    public var configurationFilter: String?
    public var conflictsOnly: Bool
    public var unresolvedOnly: Bool

    public init(
        searchText: String = "",
        moduleFilter: String? = nil,
        configurationFilter: String? = nil,
        conflictsOnly: Bool = false,
        unresolvedOnly: Bool = false
    ) {
        self.searchText = searchText
        self.moduleFilter = moduleFilter
        self.configurationFilter = configurationFilter
        self.conflictsOnly = conflictsOnly
        self.unresolvedOnly = unresolvedOnly
    }

    public var isDefault: Bool {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && moduleFilter == nil
            && configurationFilter == nil
            && !conflictsOnly
            && !unresolvedOnly
    }
}

public struct DependencyExplorerState: Hashable, Sendable {
    public static let maxPathsPerConfiguration = 64
    private static let maxQueueExpansionsPerConfiguration = 2_048

    public let coverage: EvidenceState
    public let components: [DependencyComponentSummary]
    public let modules: [String]
    public let configurations: [String]
    public let configurationCount: Int
    public let edgeCount: Int
    public let totalConflictCount: Int
    public let totalUnresolvedCount: Int
    private let configurationModules: [String: String]

    public init(graphs: [ResolvedConfigurationGraph], coverage: EvidenceState = .observed) {
        self.coverage = coverage
        self.configurationCount = graphs.count
        self.edgeCount = graphs.reduce(0) { $0 + $1.edges.count }
        self.totalConflictCount = graphs.reduce(0) { $0 + $1.conflictCount }
        self.totalUnresolvedCount = graphs.reduce(0) { $0 + $1.unresolvedCount }

        var allModules: Set<String> = []
        var allConfigurations: Set<String> = []
        var configModuleMap: [String: String] = [:]

        var accumulators: [String: ComponentAccumulator] = [:]

        let sortedGraphs = graphs.sorted { $0.configurationPath < $1.configurationPath }
        for graph in sortedGraphs {
            allModules.insert(graph.modulePath)
            allConfigurations.insert(graph.configurationPath)
            configModuleMap[graph.configurationPath] = graph.modulePath

            let index = ConfigurationGraphIndex(graph: graph)
            var referencedModules: Set<String> = []

            for edge in graph.edges {
                let reqModule = edge.requestedModule
                referencedModules.insert(reqModule)
                var reqAcc = accumulators[reqModule] ?? ComponentAccumulator()
                if let version = edge.requestedVersion {
                    reqAcc.requestedVersions.insert(version)
                }
                reqAcc.configurations.insert(graph.configurationPath)
                reqAcc.requestingModules.insert(graph.modulePath)
                if edge.conflict { reqAcc.hasConflicts = true }
                if edge.unresolved { reqAcc.hasUnresolved = true }
                for reason in DependencySelectionReasonPolicy.sanitized(edge.selectionReasons) {
                    reqAcc.selectionReasons.insert(reason)
                }
                if edge.selected != nil, edge.selectedModule == reqModule,
                    let version = edge.selectedVersion
                {
                    reqAcc.selectedVersions.insert(version)
                }
                accumulators[reqModule] = reqAcc

                if let selModule = edge.selectedModule, selModule != reqModule {
                    referencedModules.insert(selModule)
                    var selAcc = accumulators[selModule] ?? ComponentAccumulator()
                    if let version = edge.selectedVersion {
                        selAcc.selectedVersions.insert(version)
                    }
                    selAcc.configurations.insert(graph.configurationPath)
                    selAcc.requestingModules.insert(graph.modulePath)
                    if edge.conflict { selAcc.hasConflicts = true }
                    if edge.unresolved { selAcc.hasUnresolved = true }
                    for reason in DependencySelectionReasonPolicy.sanitized(edge.selectionReasons) {
                        selAcc.selectionReasons.insert(reason)
                    }
                    accumulators[selModule] = selAcc
                }
            }

            for moduleID in referencedModules.sorted() {
                let traversal = index.paths(
                    to: moduleID,
                    maxPaths: Self.maxPathsPerConfiguration,
                    maxExpansions: Self.maxQueueExpansionsPerConfiguration
                )
                guard var acc = accumulators[moduleID] else { continue }
                acc.paths.append(contentsOf: traversal.paths)
                if traversal.truncated { acc.pathsTruncated = true }
                accumulators[moduleID] = acc
            }
        }

        self.modules = allModules.sorted()
        self.configurations = allConfigurations.sorted()
        self.configurationModules = configModuleMap

        self.components = accumulators.map { moduleID, acc in
            let uniquePaths = Self.deduplicatedAndSorted(acc.paths)
            return DependencyComponentSummary(
                moduleID: moduleID,
                selectedVersions: acc.selectedVersions.sorted(),
                requestedVersions: acc.requestedVersions.sorted(),
                configurations: acc.configurations.sorted(),
                requestingModules: acc.requestingModules.sorted(),
                hasConflicts: acc.hasConflicts,
                hasUnresolved: acc.hasUnresolved,
                selectionReasons: acc.selectionReasons.sorted(),
                paths: uniquePaths,
                pathsTruncated: acc.pathsTruncated
            )
        }.sorted { lhs, rhs in
            let lhsFlagged = lhs.hasConflicts || lhs.hasUnresolved
            let rhsFlagged = rhs.hasConflicts || rhs.hasUnresolved
            if lhsFlagged != rhsFlagged {
                return lhsFlagged && !rhsFlagged
            }
            return lhs.moduleID < rhs.moduleID
        }
    }

    public func configurations(in modulePath: String?) -> [String] {
        guard let modulePath else { return configurations }
        return configurations.filter { configurationModules[$0] == modulePath }
    }

    public func search(using filter: DependencyExplorerFilter) -> [DependencyComponentSummary] {
        let query = filter.searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        return components.filter { component in
            if let moduleFilter = filter.moduleFilter,
                !component.requestingModules.contains(moduleFilter)
            {
                return false
            }
            if let configurationFilter = filter.configurationFilter,
                !component.configurations.contains(configurationFilter)
            {
                return false
            }

            if filter.conflictsOnly || filter.unresolvedOnly {
                let matchingScopePaths = component.paths.filter { path in
                    if let moduleFilter = filter.moduleFilter, path.modulePath != moduleFilter {
                        return false
                    }
                    if let configurationFilter = filter.configurationFilter,
                        path.configurationPath != configurationFilter
                    {
                        return false
                    }
                    return true
                }
                if filter.conflictsOnly {
                    let hasScopedConflict = matchingScopePaths.isEmpty
                        ? component.hasConflicts
                        : matchingScopePaths.contains(where: \.hasConflict)
                    if !hasScopedConflict { return false }
                }
                if filter.unresolvedOnly {
                    let hasScopedUnresolved = matchingScopePaths.isEmpty
                        ? component.hasUnresolved
                        : matchingScopePaths.contains(where: \.isUnresolved)
                    if !hasScopedUnresolved { return false }
                }
            }

            guard !query.isEmpty else { return true }

            if component.moduleID.lowercased().contains(query) {
                return true
            }
            if component.selectedVersions.contains(where: {
                $0.lowercased().contains(query)
                    || "\(component.moduleID):\($0)".lowercased().contains(query)
            }) {
                return true
            }
            if component.requestedVersions.contains(where: {
                $0.lowercased().contains(query)
                    || "\(component.moduleID):\($0)".lowercased().contains(query)
            }) {
                return true
            }
            if component.selectionReasons.contains(where: { $0.lowercased().contains(query) }) {
                return true
            }
            return false
        }
    }

    public func paths(to moduleOrCoordinate: String) -> [DependencyPath] {
        let trimmed = moduleOrCoordinate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let targetModule = DependencyEdge.moduleIdentifier(from: trimmed)
        let targetVersion = DependencyEdge.versionComponent(from: trimmed)

        guard let component = components.first(where: {
            $0.moduleID.caseInsensitiveCompare(targetModule) == .orderedSame
        }) else {
            return []
        }

        guard targetVersion != nil else {
            return component.paths
        }

        return component.paths.filter { path in
            guard let last = path.steps.last else { return false }
            if let selected = last.selected,
                selected.caseInsensitiveCompare(trimmed) == .orderedSame
            {
                return true
            }
            return last.requested.caseInsensitiveCompare(trimmed) == .orderedSame
        }
    }

    private static func deduplicatedAndSorted(_ paths: [DependencyPath]) -> [DependencyPath] {
        var seen: Set<String> = []
        var unique: [DependencyPath] = []
        for path in paths where seen.insert(path.id).inserted {
            unique.append(path)
        }
        return unique.sorted { lhs, rhs in
            if lhs.configurationPath != rhs.configurationPath {
                return lhs.configurationPath < rhs.configurationPath
            }
            if lhs.depth != rhs.depth {
                return lhs.depth < rhs.depth
            }
            if lhs.formattedChain != rhs.formattedChain {
                return lhs.formattedChain < rhs.formattedChain
            }
            return lhs.id < rhs.id
        }
    }
}

private struct ComponentAccumulator {
    var selectedVersions: Set<String> = []
    var requestedVersions: Set<String> = []
    var configurations: Set<String> = []
    var requestingModules: Set<String> = []
    var hasConflicts = false
    var hasUnresolved = false
    var selectionReasons: Set<String> = []
    var paths: [DependencyPath] = []
    var pathsTruncated = false
}

private struct TraversalResult {
    let paths: [DependencyPath]
    let truncated: Bool
}

private struct ConfigurationGraphIndex {
    let graph: ResolvedConfigurationGraph
    let outgoing: [String: [DependencyEdge]]
    let roots: [String]
    let allSources: [String]

    init(graph: ResolvedConfigurationGraph) {
        self.graph = graph

        var map: [String: [DependencyEdge]] = [:]
        var incomingTargets: Set<String> = []
        var sources: Set<String> = []

        for edge in graph.edges {
            map[edge.from, default: []].append(edge)
            sources.insert(edge.from)
            if let selected = edge.selected {
                incomingTargets.insert(selected)
            }
        }

        for (node, edges) in map {
            map[node] = edges.sorted { lhs, rhs in
                if lhs.requested != rhs.requested { return lhs.requested < rhs.requested }
                let leftSel = lhs.selected ?? ""
                let rightSel = rhs.selected ?? ""
                if leftSel != rightSel { return leftSel < rightSel }
                return lhs.id < rhs.id
            }
        }

        self.outgoing = map
        self.allSources = sources.sorted()

        var discoveredRoots: [String] = []
        if map[graph.modulePath] != nil {
            discoveredRoots.append(graph.modulePath)
        }
        let orphanSources = sources
            .filter { $0 != graph.modulePath && !incomingTargets.contains($0) }
            .sorted()
        discoveredRoots.append(contentsOf: orphanSources)
        self.roots = discoveredRoots
    }

    func paths(to targetModule: String, maxPaths: Int, maxExpansions: Int) -> TraversalResult {
        guard maxPaths > 0 else { return TraversalResult(paths: [], truncated: false) }

        var foundPaths: [DependencyPath] = []
        var seenPathIDs: Set<String> = []
        var truncated = false

        let primaryResult = bfs(
            from: roots,
            targetModule: targetModule,
            maxPaths: maxPaths,
            maxExpansions: maxExpansions,
            foundPaths: &foundPaths,
            seenPathIDs: &seenPathIDs
        )
        if primaryResult { truncated = true }

        // If edges targeting this module live inside an isolated cycle with no source root,
        // explore deterministically from cycle entry nodes without repeating visited vertices.
        if foundPaths.isEmpty, !truncated {
            let fallbackResult = bfs(
                from: allSources,
                targetModule: targetModule,
                maxPaths: maxPaths,
                maxExpansions: maxExpansions,
                foundPaths: &foundPaths,
                seenPathIDs: &seenPathIDs
            )
            if fallbackResult { truncated = true }
        }

        return TraversalResult(paths: foundPaths, truncated: truncated)
    }

    private func bfs(
        from startNodes: [String],
        targetModule: String,
        maxPaths: Int,
        maxExpansions: Int,
        foundPaths: inout [DependencyPath],
        seenPathIDs: inout Set<String>
    ) -> Bool {
        struct QueueEntry {
            let node: String
            let steps: [DependencyPathStep]
            let visited: Set<String>
        }

        var queue: [QueueEntry] = startNodes.map { node in
            QueueEntry(node: node, steps: [], visited: [node])
        }
        var head = 0
        var expansions = 0

        while head < queue.count {
            if foundPaths.count >= maxPaths {
                return true
            }
            if expansions >= maxExpansions {
                return true
            }
            let current = queue[head]
            head += 1
            expansions += 1

            guard let edges = outgoing[current.node] else { continue }
            for edge in edges {
                let step = DependencyPathStep(edge: edge)
                let nextSteps = current.steps + [step]
                let matchesTarget =
                    edge.requestedModule == targetModule || edge.selectedModule == targetModule

                if matchesTarget {
                    let path = DependencyPath(
                        configurationPath: graph.configurationPath,
                        modulePath: graph.modulePath,
                        configurationName: graph.configurationName,
                        steps: nextSteps
                    )
                    if seenPathIDs.insert(path.id).inserted {
                        foundPaths.append(path)
                        if foundPaths.count >= maxPaths {
                            return true
                        }
                    }
                    continue
                }

                guard let nextNode = edge.selected,
                    !current.visited.contains(nextNode),
                    outgoing[nextNode] != nil
                else {
                    continue
                }

                var nextVisited = current.visited
                nextVisited.insert(nextNode)
                queue.append(QueueEntry(node: nextNode, steps: nextSteps, visited: nextVisited))
            }
        }

        return false
    }
}
