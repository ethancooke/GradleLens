import Foundation

public enum ConfigurationCostKind: String, Codable, Hashable, Sendable, CaseIterable {
    case settings
    case project
    case plugin
    case script
    case callback

    public var displayName: String {
        switch self {
        case .settings: "Settings"
        case .project: "Project evaluation"
        case .plugin: "Plugin application"
        case .script: "Build script"
        case .callback: "Lifecycle callback"
        }
    }
}

public struct ConfigurationCostNode: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let name: String
    public let kind: ConfigurationCostKind
    public let inclusiveDuration: TimeInterval
    public let children: [ConfigurationCostNode]

    public init(
        id: String,
        name: String,
        kind: ConfigurationCostKind,
        inclusiveDuration: TimeInterval,
        children: [ConfigurationCostNode] = []
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.inclusiveDuration = inclusiveDuration.isFinite ? max(0, inclusiveDuration) : 0
        self.children = children
    }

    public var rawChildrenDuration: TimeInterval {
        children.reduce(0) { $0 + $1.inclusiveDuration }
    }

    /// Direct child durations clamped to `inclusiveDuration` so nested work never inflates parent totals.
    public var nestedDuration: TimeInterval {
        min(inclusiveDuration, rawChildrenDuration)
    }

    /// Residual time attributed to this scope after subtracting clamped direct children.
    public var selfDuration: TimeInterval {
        max(0, inclusiveDuration - nestedDuration)
    }

    /// True when direct children sum to more than this scope's measured wall-clock envelope
    /// (for example due to concurrent evaluation or clock jitter).
    public var hasOverlapOverflow: Bool {
        rawChildrenDuration > inclusiveDuration + 0.001
    }

    /// True when any node in this subtree reports overlapping child durations exceeding its parent.
    public var subtreeHasOverlapOverflow: Bool {
        hasOverlapOverflow || children.contains { $0.subtreeHasOverlapOverflow }
    }

    public var flattenedDescendants: [ConfigurationCostNode] {
        var result: [ConfigurationCostNode] = []
        for child in children {
            result.append(child)
            result.append(contentsOf: child.flattenedDescendants)
        }
        return result
    }
}

public struct NestedConfigurationContributor: Identifiable, Hashable, Sendable {
    public var id: String { "\(projectName)|\(node.id)" }
    public let projectName: String
    public let node: ConfigurationCostNode

    public init(projectName: String, node: ConfigurationCostNode) {
        self.projectName = projectName
        self.node = node
    }
}

public struct ConfigurationAttributionReport: Hashable, Codable, Sendable {
    public let coverage: EvidenceState
    public let settingsDuration: TimeInterval?
    public let totalProjectEvaluationDuration: TimeInterval?
    public let projects: [ConfigurationCostNode]
    public let source: String?
    public let limitations: [String]

    public init(
        coverage: EvidenceState,
        settingsDuration: TimeInterval? = nil,
        totalProjectEvaluationDuration: TimeInterval? = nil,
        projects: [ConfigurationCostNode] = [],
        source: String? = nil,
        limitations: [String] = []
    ) {
        self.coverage = coverage
        self.settingsDuration = settingsDuration.flatMap { $0.isFinite ? max(0, $0) : nil }
        self.totalProjectEvaluationDuration = totalProjectEvaluationDuration.flatMap { $0.isFinite ? max(0, $0) : nil }
        self.projects = projects.sorted {
            if $0.inclusiveDuration != $1.inclusiveDuration {
                return $0.inclusiveDuration > $1.inclusiveDuration
            }
            return $0.name < $1.name
        }
        self.source = source
        self.limitations = limitations
    }

    /// Sum of top-level project inclusive durations only. Nested plugin, script, and callback
    /// nodes are excluded so they never inflate the project total.
    public var summedProjectDuration: TimeInterval {
        projects.reduce(0) { $0 + $1.inclusiveDuration }
    }

    public var slowestProjects: [ConfigurationCostNode] {
        projects.sorted {
            if $0.inclusiveDuration != $1.inclusiveDuration {
                return $0.inclusiveDuration > $1.inclusiveDuration
            }
            return $0.name < $1.name
        }
    }

    /// Nested plugin, script, and lifecycle callback nodes across all projects, ranked slowest-first.
    /// These costs are already included inside their parent project's `inclusiveDuration`.
    public var topNestedContributors: [NestedConfigurationContributor] {
        projects.flatMap { project in
            project.flattenedDescendants.map {
                NestedConfigurationContributor(projectName: project.name, node: $0)
            }
        }
        .sorted {
            if $0.node.inclusiveDuration != $1.node.inclusiveDuration {
                return $0.node.inclusiveDuration > $1.node.inclusiveDuration
            }
            return $0.id < $1.id
        }
    }

    public var hasAnyOverlapOverflow: Bool {
        projects.contains { $0.subtreeHasOverlapOverflow }
    }

    public static func missingConfigurationCacheReuse(
        limitations: [String] = [
            "Configuration-cache reuse skipped configuration callbacks; durations are unavailable rather than 0ms."
        ]
    ) -> ConfigurationAttributionReport {
        ConfigurationAttributionReport(
            coverage: .missing,
            settingsDuration: nil,
            totalProjectEvaluationDuration: nil,
            projects: [],
            source: "configuration-cache-reuse",
            limitations: limitations
        )
    }
}

public enum ConfigurationAttributionParser: Sendable {
    private struct WireReport: Decodable {
        let schemaVersion: Int?
        let coverage: String?
        let source: String?
        let settingsDuration: TimeInterval?
        let totalProjectEvaluationDuration: TimeInterval?
        let projects: [WireNode]?
        let limitations: [String]?
    }

    private struct WireNode: Decodable {
        let id: String
        let name: String
        let kind: String
        let inclusiveDuration: TimeInterval
        let children: [WireNode]?
    }

    public static func parse(jsonData: Data) throws -> ConfigurationAttributionReport {
        let decoder = JSONDecoder()
        let wire: WireReport
        do {
            wire = try decoder.decode(WireReport.self, from: jsonData)
        } catch {
            throw GradleLensError.io("Invalid configuration attribution JSON: \(error.localizedDescription)")
        }

        if let version = wire.schemaVersion, version != 1 {
            throw GradleLensError.io("Unsupported configuration attribution schemaVersion: \(version)")
        }

        let coverage = parseCoverage(wire.coverage)
        if coverage == .missing || coverage == .disabled {
            return ConfigurationAttributionReport(
                coverage: coverage,
                settingsDuration: nil,
                totalProjectEvaluationDuration: nil,
                projects: [],
                source: wire.source,
                limitations: wire.limitations ?? []
            )
        }

        let nodes = try (wire.projects ?? []).map(convertNode)
        if let settings = wire.settingsDuration, (!settings.isFinite || settings < 0) {
            throw GradleLensError.io("Invalid settingsDuration in configuration attribution report")
        }
        if let total = wire.totalProjectEvaluationDuration, (!total.isFinite || total < 0) {
            throw GradleLensError.io("Invalid totalProjectEvaluationDuration in configuration attribution report")
        }

        let effectiveCoverage: EvidenceState
        if coverage == .observed && nodes.isEmpty && wire.settingsDuration == nil && wire.totalProjectEvaluationDuration == nil {
            effectiveCoverage = .empty
        } else {
            effectiveCoverage = coverage
        }

        return ConfigurationAttributionReport(
            coverage: effectiveCoverage,
            settingsDuration: wire.settingsDuration,
            totalProjectEvaluationDuration: wire.totalProjectEvaluationDuration,
            projects: nodes,
            source: wire.source,
            limitations: wire.limitations ?? []
        )
    }

    public static func fromProfileConfiguration(
        _ entries: [NamedDuration],
        settingsDuration: TimeInterval? = nil,
        totalProjectEvaluationDuration: TimeInterval? = nil,
        source: String = "profile-html"
    ) -> ConfigurationAttributionReport {
        let cleanEntries = entries.filter { $0.duration.isFinite && $0.duration >= 0 }
        let nodes = cleanEntries.enumerated().map { index, entry in
            let id = entry.name.isEmpty ? "project-\(index)" : entry.name
            return ConfigurationCostNode(
                id: id,
                name: entry.name.isEmpty ? "(unnamed project)" : entry.name,
                kind: .project,
                inclusiveDuration: entry.duration,
                children: []
            )
        }

        let hasSettings = settingsDuration.map { $0.isFinite && $0 >= 0 } ?? false
        let hasTotal = totalProjectEvaluationDuration.map { $0.isFinite && $0 >= 0 } ?? false

        let coverage: EvidenceState
        if !nodes.isEmpty {
            coverage = .observed
        } else if hasSettings || hasTotal {
            coverage = .partial
        } else {
            coverage = .missing
        }

        let limitations: [String] = nodes.isEmpty ? [] : [
            "HTML profiles report per-project configuration totals only; plugin, script, and lifecycle callback breakdowns are unavailable."
        ]

        return ConfigurationAttributionReport(
            coverage: coverage,
            settingsDuration: hasSettings ? settingsDuration : nil,
            totalProjectEvaluationDuration: hasTotal ? totalProjectEvaluationDuration : nil,
            projects: nodes,
            source: source,
            limitations: limitations
        )
    }

    public static func fromProfileReport(_ report: ProfileReport) -> ConfigurationAttributionReport {
        let available = report.summary.available
        let settings = (available?.contains("Settings and buildSrc") ?? true)
            ? report.summary.settingsAndBuildSrc
            : nil
        let configuring = (available?.contains("Configuring Projects") ?? true)
            ? report.summary.configuringProjects
            : nil
        return fromProfileConfiguration(
            report.configuration,
            settingsDuration: settings,
            totalProjectEvaluationDuration: configuring,
            source: "profile-html"
        )
    }

    private static func parseCoverage(_ raw: String?) -> EvidenceState {
        guard let raw else { return .missing }
        if let state = EvidenceState(rawValue: raw) {
            return state
        }
        switch raw.lowercased() {
        case "observed": return .observed
        case "empty", "observed empty": return .empty
        case "partial": return .partial
        case "disabled": return .disabled
        case "missing": return .missing
        default: return .missing
        }
    }

    private static func convertNode(_ wire: WireNode) throws -> ConfigurationCostNode {
        guard wire.inclusiveDuration.isFinite, wire.inclusiveDuration >= 0 else {
            throw GradleLensError.io("Invalid inclusiveDuration for node '\(wire.id)'")
        }
        guard let kind = ConfigurationCostKind(rawValue: wire.kind.lowercased()) else {
            throw GradleLensError.io("Unsupported configuration cost kind '\(wire.kind)' for node '\(wire.id)'")
        }
        let children = try (wire.children ?? []).map(convertNode)
        return ConfigurationCostNode(
            id: wire.id,
            name: wire.name,
            kind: kind,
            inclusiveDuration: wire.inclusiveDuration,
            children: children
        )
    }
}
