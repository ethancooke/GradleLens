import Foundation

public struct PortableScanSelection: Hashable, Codable, Sendable {
    public var includeTaskTimings: Bool
    public var includeTraceMetadata: Bool
    public var includeTestMetadata: Bool
    public var includeDependencyGraphs: Bool
    public var includeGitMetadata: Bool
    public var includeContextTags: Bool

    public init(
        includeTaskTimings: Bool = true,
        includeTraceMetadata: Bool = false,
        includeTestMetadata: Bool = true,
        includeDependencyGraphs: Bool = false,
        includeGitMetadata: Bool = false,
        includeContextTags: Bool = true
    ) {
        self.includeTaskTimings = includeTaskTimings
        self.includeTraceMetadata = includeTraceMetadata
        self.includeTestMetadata = includeTestMetadata
        self.includeDependencyGraphs = includeDependencyGraphs
        self.includeGitMetadata = includeGitMetadata
        self.includeContextTags = includeContextTags
    }

    public static let defaultSanitized = PortableScanSelection()
}

public struct PortableScanRun: Identifiable, Hashable, Codable, Sendable {
    public let id: UUID
    public let projectLabel: String
    public let startedAt: Date
    public let duration: TimeInterval
    public let outcome: BuildOutcome
    public let requestedTasks: [String]
    public let gradleVersion: String?
    public let gitBranch: String?
    public let gitCommit: String?
    public let context: RunContext
    public let report: ProfileReport?
    public let tags: [String]
    public let trigger: String?

    public init(
        id: UUID,
        projectLabel: String,
        startedAt: Date,
        duration: TimeInterval,
        outcome: BuildOutcome,
        requestedTasks: [String],
        gradleVersion: String? = nil,
        gitBranch: String? = nil,
        gitCommit: String? = nil,
        context: RunContext,
        report: ProfileReport? = nil,
        tags: [String] = [],
        trigger: String? = nil
    ) {
        self.id = id
        self.projectLabel = projectLabel
        self.startedAt = startedAt
        self.duration = duration
        self.outcome = outcome
        self.requestedTasks = requestedTasks
        self.gradleVersion = gradleVersion
        self.gitBranch = gitBranch
        self.gitCommit = gitCommit
        self.context = context
        self.report = report
        self.tags = tags
        self.trigger = trigger
    }
}

public struct PortableScanBundle: Identifiable, Hashable, Codable, Sendable {
    public enum BundleKind: String, Codable, Hashable, Sendable {
        case singleRun
        case comparison
    }

    public static let currentSchemaVersion = 1
    public static let maxByteSize = 16 * 1024 * 1024

    public let schemaVersion: Int
    public let bundleID: UUID
    public let exportedAt: Date
    public let exporterCollectorVersion: String
    public let selection: PortableScanSelection
    public let kind: BundleKind
    public let runs: [PortableScanRun]
    public let privateDiagnosticsExcluded: Bool

    public var id: UUID { bundleID }

    public init(
        schemaVersion: Int = PortableScanBundle.currentSchemaVersion,
        bundleID: UUID = UUID(),
        exportedAt: Date = .now,
        exporterCollectorVersion: String = ReportContract.collectorVersion,
        selection: PortableScanSelection = .defaultSanitized,
        kind: BundleKind,
        runs: [PortableScanRun],
        privateDiagnosticsExcluded: Bool = true
    ) {
        self.schemaVersion = schemaVersion
        self.bundleID = bundleID
        self.exportedAt = exportedAt
        self.exporterCollectorVersion = exporterCollectorVersion
        self.selection = selection
        self.kind = kind
        self.runs = runs
        self.privateDiagnosticsExcluded = privateDiagnosticsExcluded
    }
}
