import Foundation

public enum DependencyDiffCoverage: String, Hashable, Sendable {
    case comparable = "Comparable"
    case missingOnBaseline = "Missing on Run A"
    case missingOnCandidate = "Missing on Run B"
    case missingOnBoth = "Missing on both runs"
    case differentProjects = "Different projects"

    public var isComparable: Bool {
        self == .comparable
    }
}

public enum DependencyChangeKind: String, Hashable, Sendable, CaseIterable {
    case added = "Added"
    case removed = "Removed"
    case versionChanged = "Version changed"
    case becameUnresolved = "Became unresolved"
    case resolved = "Now resolved"
}

public enum ConfigurationCoverageStatus: String, Hashable, Sendable {
    case compared = "Compared"
    case onlyObservedInBaseline = "Only observed in Run A"
    case onlyObservedInCandidate = "Only observed in Run B"
}

public struct DependencyChange: Identifiable, Hashable, Sendable {
    public let id: String
    public let configurationPath: String
    public let moduleID: String
    public let kind: DependencyChangeKind
    public let baselineVersion: String?
    public let candidateVersion: String?
    public let isDirect: Bool
    public let introducedByDirectChange: String?
    public let newConflict: Bool
    public let selectionReasons: [String]

    public init(
        configurationPath: String,
        moduleID: String,
        kind: DependencyChangeKind,
        baselineVersion: String? = nil,
        candidateVersion: String? = nil,
        isDirect: Bool,
        introducedByDirectChange: String? = nil,
        newConflict: Bool = false,
        selectionReasons: [String] = []
    ) {
        self.id = "\(configurationPath)#\(moduleID)"
        self.configurationPath = configurationPath
        self.moduleID = moduleID
        self.kind = kind
        self.baselineVersion = baselineVersion
        self.candidateVersion = candidateVersion
        self.isDirect = isDirect
        self.introducedByDirectChange = introducedByDirectChange
        self.newConflict = newConflict
        self.selectionReasons = selectionReasons
    }
}

public struct ConfigurationGraphDiff: Identifiable, Hashable, Sendable {
    public let id: String
    public let configurationPath: String
    public let modulePath: String
    public let configurationName: String
    public let status: ConfigurationCoverageStatus
    public let changes: [DependencyChange]

    public init(
        configurationPath: String,
        modulePath: String,
        configurationName: String,
        status: ConfigurationCoverageStatus,
        changes: [DependencyChange] = []
    ) {
        self.id = configurationPath
        self.configurationPath = configurationPath
        self.modulePath = modulePath
        self.configurationName = configurationName
        self.status = status
        // Enforce invariant: only compared configurations can emit changes.
        self.changes = status == .compared ? changes : []
    }

    public var addedCount: Int {
        changes.count(where: { $0.kind == .added })
    }

    public var removedCount: Int {
        changes.count(where: { $0.kind == .removed })
    }

    public var versionChangedCount: Int {
        changes.count(where: { $0.kind == .versionChanged })
    }
}

public struct DependencyComparison: Hashable, Sendable {
    public let coverage: DependencyDiffCoverage
    public let coverageMessage: String
    public let configurations: [ConfigurationGraphDiff]
    public let allChanges: [DependencyChange]
    public let addedCount: Int
    public let removedCount: Int
    public let versionChangedCount: Int
    public let unobservedConfigurationCount: Int

    public init(
        coverage: DependencyDiffCoverage,
        coverageMessage: String,
        configurations: [ConfigurationGraphDiff]
    ) {
        self.coverage = coverage
        self.coverageMessage = coverageMessage
        if coverage == .comparable {
            self.configurations = configurations
            let flattened = configurations.filter { $0.status == .compared }.flatMap(\.changes)
            self.allChanges = flattened
            self.addedCount = flattened.count(where: { $0.kind == .added })
            self.removedCount = flattened.count(where: { $0.kind == .removed })
            self.versionChangedCount = flattened.count(where: { $0.kind == .versionChanged })
            self.unobservedConfigurationCount = configurations.count(where: { $0.status != .compared })
        } else {
            // Enforce invariant: missing or mismatched coverage never emits additions/removals.
            self.configurations = []
            self.allChanges = []
            self.addedCount = 0
            self.removedCount = 0
            self.versionChangedCount = 0
            self.unobservedConfigurationCount = 0
        }
    }

    public static func compare(baseline: BuildDetail, candidate: BuildDetail) -> DependencyComparison {
        guard baseline.record.projectID == candidate.record.projectID else {
            return DependencyComparison(
                coverage: .differentProjects,
                coverageMessage: "These runs belong to different projects. Dependency graphs are not compared across projects.",
                configurations: []
            )
        }

        let baselineGraphs = baseline.report?.dependencyGraphs
        let candidateGraphs = candidate.report?.dependencyGraphs
        let baselineCoverage = effectiveDependencyCoverage(for: baseline)
        let candidateCoverage = effectiveDependencyCoverage(for: candidate)

        return compare(
            baselineGraphs: baselineGraphs,
            baselineCoverage: baselineCoverage,
            candidateGraphs: candidateGraphs,
            candidateCoverage: candidateCoverage
        )
    }

    public static func compare(
        baselineGraphs: [ResolvedConfigurationGraph]?,
        baselineCoverage: EvidenceState,
        candidateGraphs: [ResolvedConfigurationGraph]?,
        candidateCoverage: EvidenceState
    ) -> DependencyComparison {
        let hasBaseline = baselineCoverage.isObserved && baselineGraphs != nil
        let hasCandidate = candidateCoverage.isObserved && candidateGraphs != nil

        switch (hasBaseline, hasCandidate) {
        case (false, false):
            return DependencyComparison(
                coverage: .missingOnBoth,
                coverageMessage: "Neither run captured dependency graph evidence (for example, configuration-cache reuse skips resolution callbacks, or dependency capture was disabled). No dependency additions or removals are inferred.",
                configurations: []
            )
        case (false, true):
            return DependencyComparison(
                coverage: .missingOnBaseline,
                coverageMessage: "Run A lacks dependency graph coverage (state: \(baselineCoverage.rawValue.lowercased())). Configuration-cache reuse skips graph callbacks, so dependencies in Run B are not reported as additions.",
                configurations: []
            )
        case (true, false):
            return DependencyComparison(
                coverage: .missingOnCandidate,
                coverageMessage: "Run B lacks dependency graph coverage (state: \(candidateCoverage.rawValue.lowercased())). Configuration-cache reuse skips graph callbacks, so dependencies from Run A are not reported as removals.",
                configurations: []
            )
        case (true, true):
            let baseList = baselineGraphs ?? []
            let candList = candidateGraphs ?? []
            let baseByPath = Dictionary(baseList.map { ($0.configurationPath, $0) }, uniquingKeysWith: { _, latest in latest })
            let candByPath = Dictionary(candList.map { ($0.configurationPath, $0) }, uniquingKeysWith: { _, latest in latest })

            let allPaths = Set(baseByPath.keys).union(candByPath.keys).sorted()
            var diffs: [ConfigurationGraphDiff] = []
            diffs.reserveCapacity(allPaths.count)

            for path in allPaths {
                switch (baseByPath[path], candByPath[path]) {
                case let (.some(baseGraph), .some(candGraph)):
                    let changes = diffConfiguration(baseline: baseGraph, candidate: candGraph)
                    diffs.append(
                        ConfigurationGraphDiff(
                            configurationPath: path,
                            modulePath: candGraph.modulePath,
                            configurationName: candGraph.configurationName,
                            status: .compared,
                            changes: changes
                        )
                    )
                case let (.some(baseGraph), nil):
                    diffs.append(
                        ConfigurationGraphDiff(
                            configurationPath: path,
                            modulePath: baseGraph.modulePath,
                            configurationName: baseGraph.configurationName,
                            status: .onlyObservedInBaseline,
                            changes: []
                        )
                    )
                case let (nil, .some(candGraph)):
                    diffs.append(
                        ConfigurationGraphDiff(
                            configurationPath: path,
                            modulePath: candGraph.modulePath,
                            configurationName: candGraph.configurationName,
                            status: .onlyObservedInCandidate,
                            changes: []
                        )
                    )
                case (nil, nil):
                    continue
                }
            }

            let comparedCount = diffs.count(where: { $0.status == .compared })
            let unobservedCount = diffs.count(where: { $0.status != .compared })
            let message: String
            if comparedCount == 0 && unobservedCount == 0 {
                message = "Both runs observed empty configuration sets. No dependency differences were found."
            } else if unobservedCount > 0 {
                message = "Compared \(comparedCount) \(comparedCount == 1 ? "configuration" : "configurations") observed in both runs. \(unobservedCount) \(unobservedCount == 1 ? "configuration was" : "configurations were") observed on only one side and excluded from additions and removals."
            } else {
                message = "Compared \(comparedCount) \(comparedCount == 1 ? "configuration" : "configurations") observed in both runs."
            }

            return DependencyComparison(
                coverage: .comparable,
                coverageMessage: message,
                configurations: diffs
            )
        }
    }

    private static func effectiveDependencyCoverage(for detail: BuildDetail) -> EvidenceState {
        if let explicit = detail.record.context.coverage {
            return explicit.dependencies
        }
        guard let graphs = detail.report?.dependencyGraphs else {
            return .missing
        }
        return graphs.isEmpty ? .empty : .observed
    }

    private struct ModuleSnapshot {
        let moduleID: String
        var resolvedVersions: Set<String> = []
        var requestedVersions: Set<String> = []
        var isDirect = false
        var hasConflict = false
        var hasResolved = false
        var hasUnresolved = false
        var selectionReasons: [String] = []
        private var seenReasons: Set<String> = []

        init(moduleID: String) {
            self.moduleID = moduleID
        }

        var isUnresolvedOnly: Bool {
            hasUnresolved && !hasResolved
        }

        var resolvedVersionLabel: String? {
            if resolvedVersions.isEmpty { return nil }
            if resolvedVersions.count == 1 { return resolvedVersions.first }
            return resolvedVersions.sorted().joined(separator: ", ")
        }

        var requestedVersionLabel: String? {
            if requestedVersions.isEmpty { return nil }
            if requestedVersions.count == 1 { return requestedVersions.first }
            return requestedVersions.sorted().joined(separator: ", ")
        }

        mutating func record(_ edge: DependencyEdge, isDirect: Bool) {
            if isDirect { self.isDirect = true }
            if edge.conflict { hasConflict = true }
            if edge.unresolved {
                hasUnresolved = true
                if let version = edge.requestedVersion {
                    requestedVersions.insert(version)
                }
            } else {
                hasResolved = true
                if let version = edge.selectedVersion {
                    resolvedVersions.insert(version)
                }
                if let version = edge.requestedVersion {
                    requestedVersions.insert(version)
                }
            }
            for reason in edge.selectionReasons where seenReasons.insert(reason).inserted {
                selectionReasons.append(reason)
            }
        }
    }

    private static func diffConfiguration(
        baseline: ResolvedConfigurationGraph,
        candidate: ResolvedConfigurationGraph
    ) -> [DependencyChange] {
        let baseModules = indexModules(in: baseline)
        let candModules = indexModules(in: candidate)
        let allModuleIDs = Set(baseModules.keys).union(candModules.keys).sorted()

        var rawChanges: [DependencyChange] = []
        for moduleID in allModuleIDs {
            let base = baseModules[moduleID]
            let cand = candModules[moduleID]

            let kind: DependencyChangeKind
            let baselineVersion: String?
            let candidateVersion: String?
            let isDirect: Bool
            let newConflict: Bool
            let selectionReasons: [String]

            switch (base, cand) {
            case let (nil, .some(c)):
                kind = c.isUnresolvedOnly ? .becameUnresolved : .added
                baselineVersion = nil
                candidateVersion = c.isUnresolvedOnly ? c.requestedVersionLabel : c.resolvedVersionLabel
                isDirect = c.isDirect
                newConflict = c.hasConflict
                selectionReasons = c.selectionReasons

            case let (.some(b), nil):
                kind = .removed
                baselineVersion = b.isUnresolvedOnly ? b.requestedVersionLabel : b.resolvedVersionLabel
                candidateVersion = nil
                isDirect = b.isDirect
                newConflict = false
                selectionReasons = b.selectionReasons

            case let (.some(b), .some(c)):
                isDirect = c.isDirect
                newConflict = c.hasConflict && !b.hasConflict
                selectionReasons = c.selectionReasons

                if b.isUnresolvedOnly && !c.isUnresolvedOnly {
                    kind = .resolved
                    baselineVersion = b.requestedVersionLabel
                    candidateVersion = c.resolvedVersionLabel
                } else if !b.isUnresolvedOnly && c.isUnresolvedOnly {
                    kind = .becameUnresolved
                    baselineVersion = b.resolvedVersionLabel
                    candidateVersion = c.requestedVersionLabel
                } else if b.isUnresolvedOnly && c.isUnresolvedOnly {
                    let bReq = b.requestedVersionLabel
                    let cReq = c.requestedVersionLabel
                    guard bReq != cReq else { continue }
                    kind = .versionChanged
                    baselineVersion = bReq
                    candidateVersion = cReq
                } else {
                    let bVer = b.resolvedVersionLabel
                    let cVer = c.resolvedVersionLabel
                    guard bVer != cVer else { continue }
                    kind = .versionChanged
                    baselineVersion = bVer
                    candidateVersion = cVer
                }

            case (nil, nil):
                continue
            }

            rawChanges.append(
                DependencyChange(
                    configurationPath: candidate.configurationPath,
                    moduleID: moduleID,
                    kind: kind,
                    baselineVersion: baselineVersion,
                    candidateVersion: candidateVersion,
                    isDirect: isDirect,
                    introducedByDirectChange: nil,
                    newConflict: newConflict,
                    selectionReasons: selectionReasons
                )
            )
        }

        let parentsByModule = reverseModuleEdges(in: candidate)
        let changedDirectByModule = Dictionary(
            rawChanges.filter(\.isDirect).map { ($0.moduleID, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        let attributed = rawChanges.map { change -> DependencyChange in
            guard !change.isDirect,
                  change.kind == .versionChanged
                      || change.kind == .added
                      || change.kind == .becameUnresolved
                      || change.kind == .resolved
            else {
                return change
            }
            let cause = findChangedDirectAncestor(
                for: change.moduleID,
                parentsByModule: parentsByModule,
                changedDirectByModule: changedDirectByModule
            )
            guard let cause else { return change }
            return DependencyChange(
                configurationPath: change.configurationPath,
                moduleID: change.moduleID,
                kind: change.kind,
                baselineVersion: change.baselineVersion,
                candidateVersion: change.candidateVersion,
                isDirect: change.isDirect,
                introducedByDirectChange: cause,
                newConflict: change.newConflict,
                selectionReasons: change.selectionReasons
            )
        }

        return attributed.sorted(by: compareChanges)
    }

    private static func indexModules(in graph: ResolvedConfigurationGraph) -> [String: ModuleSnapshot] {
        var result: [String: ModuleSnapshot] = [:]
        for edge in graph.edges {
            let moduleID = edge.unresolved
                ? edge.requestedModule
                : (edge.selectedModule ?? edge.requestedModule)
            var snapshot = result[moduleID] ?? ModuleSnapshot(moduleID: moduleID)
            snapshot.record(edge, isDirect: isRootNode(edge.from, modulePath: graph.modulePath))
            result[moduleID] = snapshot
        }
        return result
    }

    private static func reverseModuleEdges(in graph: ResolvedConfigurationGraph) -> [String: [String]] {
        var map: [String: Set<String>] = [:]
        for edge in graph.edges {
            guard !isRootNode(edge.from, modulePath: graph.modulePath) else { continue }
            let childModule = edge.unresolved
                ? edge.requestedModule
                : (edge.selectedModule ?? edge.requestedModule)
            let parentModule = DependencyEdge.moduleIdentifier(from: edge.from)
            guard parentModule != childModule else { continue }
            map[childModule, default: []].insert(parentModule)
        }
        return map.mapValues { $0.sorted() }
    }

    private static func findChangedDirectAncestor(
        for moduleID: String,
        parentsByModule: [String: [String]],
        changedDirectByModule: [String: DependencyChange]
    ) -> String? {
        guard let initialParents = parentsByModule[moduleID], !initialParents.isEmpty else {
            return nil
        }
        var visited: Set<String> = [moduleID]
        var queue = initialParents
        var head = 0

        while head < queue.count {
            let current = queue[head]
            head += 1
            guard visited.insert(current).inserted else { continue }

            if let directChange = changedDirectByModule[current] {
                return formatDirectCause(directChange)
            }
            if let nextParents = parentsByModule[current] {
                queue.append(contentsOf: nextParents)
            }
        }
        return nil
    }

    private static func formatDirectCause(_ change: DependencyChange) -> String {
        switch change.kind {
        case .versionChanged:
            let before = change.baselineVersion ?? "?"
            let after = change.candidateVersion ?? "?"
            return "\(change.moduleID) (\(before) → \(after))"
        case .added:
            if let version = change.candidateVersion {
                return "\(change.moduleID) (added \(version))"
            }
            return "\(change.moduleID) (added)"
        case .resolved:
            if let version = change.candidateVersion {
                return "\(change.moduleID) (resolved \(version))"
            }
            return "\(change.moduleID) (resolved)"
        case .becameUnresolved:
            return "\(change.moduleID) (unresolved)"
        case .removed:
            if let version = change.baselineVersion {
                return "\(change.moduleID) (removed \(version))"
            }
            return "\(change.moduleID) (removed)"
        }
    }

    private static func isRootNode(_ from: String, modulePath: String) -> Bool {
        if from == modulePath || from == "project \(modulePath)" {
            return true
        }
        if modulePath == ":" && from == "root" {
            return true
        }
        return false
    }

    private static func kindPriority(_ kind: DependencyChangeKind) -> Int {
        switch kind {
        case .becameUnresolved: 0
        case .versionChanged: 1
        case .added: 2
        case .removed: 3
        case .resolved: 4
        }
    }

    private static func compareChanges(_ lhs: DependencyChange, _ rhs: DependencyChange) -> Bool {
        let lp = kindPriority(lhs.kind)
        let rp = kindPriority(rhs.kind)
        if lp != rp { return lp < rp }
        if lhs.isDirect != rhs.isDirect { return lhs.isDirect && !rhs.isDirect }
        return lhs.moduleID < rhs.moduleID
    }
}
