import Foundation

public struct MCPClientDisclosure: Hashable, Codable, Sendable {
    public let allowedProjectCount: Int
    public let allowedSummary: [String]
    public let excludedSummary: [String]
    public let transportNote: String

    public init(
        allowedProjectCount: Int,
        allowedSummary: [String],
        excludedSummary: [String],
        transportNote: String
    ) {
        self.allowedProjectCount = allowedProjectCount
        self.allowedSummary = allowedSummary
        self.excludedSummary = excludedSummary
        self.transportNote = transportNote
    }
}

public struct MCPAccessPolicy: Hashable, Codable, Sendable {
    public static let defaultOff = MCPAccessPolicy()

    public var enabled: Bool
    public var allowedProjectIDs: Set<String>
    public var revoked: Bool
    public var tokenGeneration: Int {
        didSet { tokenGeneration = max(1, tokenGeneration) }
    }

    public var readOnly: Bool { true }
    public var excludePrivateDiagnostics: Bool { true }

    public init(
        enabled: Bool = false,
        allowedProjectIDs: Set<String> = [],
        revoked: Bool = false,
        tokenGeneration: Int = 1
    ) {
        self.enabled = enabled
        self.allowedProjectIDs = allowedProjectIDs
        self.revoked = revoked
        self.tokenGeneration = max(1, tokenGeneration)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            enabled: try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? false,
            allowedProjectIDs: try container.decodeIfPresent(Set<String>.self, forKey: .allowedProjectIDs) ?? [],
            revoked: try container.decodeIfPresent(Bool.self, forKey: .revoked) ?? false,
            tokenGeneration: try container.decodeIfPresent(Int.self, forKey: .tokenGeneration) ?? 1
        )
    }

    public var isActive: Bool {
        enabled && !revoked
    }

    public func isAuthorized(sessionGeneration: Int? = nil) -> Bool {
        guard enabled, !revoked else { return false }
        if let sessionGeneration, sessionGeneration != tokenGeneration {
            return false
        }
        return true
    }

    public func isAuthorized(projectID: String, sessionGeneration: Int? = nil) -> Bool {
        guard isAuthorized(sessionGeneration: sessionGeneration) else { return false }
        let trimmed = projectID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return allowedProjectIDs.contains(projectID)
    }

    public mutating func revoke() {
        enabled = false
        revoked = true
        allowedProjectIDs.removeAll()
        tokenGeneration += 1
    }

    public var clientDisclosure: MCPClientDisclosure {
        let count = allowedProjectIDs.count
        let projectPhrase = switch count {
        case 0: "no projects are currently selected"
        case 1: "only the 1 explicitly selected project"
        default: "only the \(count) explicitly selected projects"
        }

        return MCPClientDisclosure(
            allowedProjectCount: count,
            allowedSummary: [
                "Run IDs, timestamps, durations, outcomes, and requested tasks for \(projectPhrase).",
                "Task timings, task outcomes, cache-flip summaries, and duration comparisons between runs in the same allowed project.",
                "Structured test attempt metadata (task path, suite, class, method name, attempt number, outcome, duration, and failure count).",
                "Gradle version, Git branch, and Git commit recorded on runs within allowed projects.",
            ],
            excludedSummary: [
                "Cannot run Gradle, modify project files, or change build history (enforced read-only).",
                "Cannot list, inspect, compare, or probe run IDs belonging to unselected projects.",
                "Never receives console output, test assertion bodies, stack traces, or private diagnostics.",
                "Never receives secrets, local profile or scan file paths, or script tracing contents.",
            ],
            transportNote: "Local-only, read-only MCP JSON-RPC 2.0 handler designed for local stdio transport. No network socket or HTTP server is opened."
        )
    }
}
