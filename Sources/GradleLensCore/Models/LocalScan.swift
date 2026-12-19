import Foundation

public struct LocalScanGit: Sendable, Codable, Hashable {
    public let branch: String?
    public let commit: String?
    public let dirty: Bool?

    public init(branch: String?, commit: String?, dirty: Bool?) {
        self.branch = branch
        self.commit = commit
        self.dirty = dirty
    }
}

public struct LocalScan: Sendable, Codable, Hashable {
    public let sourcePath: String
    public let schemaVersion: Int
    public let startedAt: Date
    public let finishedAt: Date?
    public let duration: TimeInterval
    public let outcome: BuildOutcome
    public let requestedTasks: [String]
    public let excludedTasks: [String]
    public let gradleVersion: String?
    public let configurationCacheRequested: Bool?
    public let git: LocalScanGit?
    public let taskExecution: TimeInterval?
    public let tasks: [ProfileTask]

    public init(
        sourcePath: String,
        schemaVersion: Int,
        startedAt: Date,
        finishedAt: Date?,
        duration: TimeInterval,
        outcome: BuildOutcome,
        requestedTasks: [String],
        excludedTasks: [String],
        gradleVersion: String?,
        configurationCacheRequested: Bool?,
        git: LocalScanGit?,
        taskExecution: TimeInterval?,
        tasks: [ProfileTask]
    ) {
        self.sourcePath = sourcePath
        self.schemaVersion = schemaVersion
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.duration = duration
        self.outcome = outcome
        self.requestedTasks = requestedTasks
        self.excludedTasks = excludedTasks
        self.gradleVersion = gradleVersion
        self.configurationCacheRequested = configurationCacheRequested
        self.git = git
        self.taskExecution = taskExecution
        self.tasks = tasks
    }

    public var sourceURL: URL {
        URL(fileURLWithPath: sourcePath)
    }
}

public enum CaptureMerge {
    public static func report(profile: ProfileReport?, scan: LocalScan?) -> ProfileReport? {
        guard let scan else { return profile }
        return ProfileReport(
            sourcePath: scan.sourcePath,
            startedAt: scan.startedAt,
            requestedTasks: scan.requestedTasks,
            summary: ProfileSummary(
                totalBuildTime: scan.duration, startup: 0, settingsAndBuildSrc: 0,
                loadingProjects: 0, configuringProjects: 0, artifactTransforms: 0,
                taskExecution: 0, available: []
            ),
            configuration: [], dependencyResolution: [], artifactTransforms: [], projectTotals: [],
            tasks: scan.tasks, declaredOutcome: scan.outcome
        )
    }
}
