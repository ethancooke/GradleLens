import Foundation

public enum ResolutionPhase: String, Codable, Hashable, Sendable, CaseIterable {
    case configuration
    case execution
    case unknown

    public var displayName: String {
        switch self {
        case .configuration: "Configuration time"
        case .execution: "Execution time"
        case .unknown: "Unknown phase"
        }
    }
}

public struct DependencyEdge: Identifiable, Hashable, Codable, Sendable {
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
        self.selectionReasons = selectionReasons
    }

    public var id: String {
        "\(from)->\(requested)->\(selected ?? "UNRESOLVED")"
    }

    public var requestedModule: String {
        Self.moduleIdentifier(from: requested)
    }

    public var requestedVersion: String? {
        Self.versionComponent(from: requested)
    }

    public var selectedModule: String? {
        selected.map(Self.moduleIdentifier(from:))
    }

    public var selectedVersion: String? {
        selected.flatMap(Self.versionComponent(from:))
    }

    public static func moduleIdentifier(from coordinate: String) -> String {
        let parts = coordinate.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count >= 3, !coordinate.hasPrefix(":") else { return coordinate }
        return "\(parts[0]):\(parts[1])"
    }

    public static func versionComponent(from coordinate: String) -> String? {
        let parts = coordinate.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count >= 3, !coordinate.hasPrefix(":") else { return nil }
        let version = String(parts[2])
        return version.isEmpty ? nil : version
    }
}

public struct ResolvedConfigurationGraph: Identifiable, Hashable, Codable, Sendable {
    public let configurationPath: String
    public let edges: [DependencyEdge]
    public let phase: ResolutionPhase
    public let duration: TimeInterval?

    public init(
        configurationPath: String,
        edges: [DependencyEdge],
        phase: ResolutionPhase = .unknown,
        duration: TimeInterval? = nil
    ) {
        self.configurationPath = configurationPath
        self.edges = edges
        self.phase = phase
        self.duration = duration.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
    }

    public var id: String { configurationPath }

    public var modulePath: String {
        let trimmed = configurationPath.hasPrefix(":") ? String(configurationPath.dropFirst()) : configurationPath
        let parts = trimmed.split(separator: ":")
        guard parts.count > 1 else { return ":" }
        return ":" + parts.dropLast().joined(separator: ":")
    }

    public var configurationName: String {
        configurationPath.split(separator: ":").last.map(String.init) ?? configurationPath
    }

    public var conflictCount: Int {
        edges.filter(\.conflict).count
    }

    public var unresolvedCount: Int {
        edges.filter(\.unresolved).count
    }
}
