import Foundation

public enum TimingBasis: String, Codable, Sendable {
    case client = "Client elapsed"
    case span = "Task span"
    case profile = "Profile total"
    case legacy = "Legacy estimate"
    case unavailable = "Time unavailable"
}

public struct RunContext: Hashable, Codable, Sendable {
    public var basis: TimingBasis
    public var exclusions: [String] = []
    public var directory = ""
    public var jdk: String?
    public var workers: Int?
    public var flags: [String] = []
    public var exitCode: Int?
    public var failure: String?
    public var scriptFailed: Bool?
    public var partial = false
    public var workOutcome: BuildOutcome?
    public var failedTasks: [String] = []
    public var schema: Int?
    public var source: ReportSource?
    public var collectorVersion: String?
    public var coverage: EvidenceCoverage?

    public init(basis: TimingBasis = .client) {
        self.basis = basis
    }

    public var reportSource: ReportSource? {
        if let source { return source }
        switch schema {
        case ReportContract.clientSchemaVersion: return .launcher
        case ReportContract.workSchemaVersion: return .automatic
        case ReportContract.legacySchemaVersion: return .legacyScan
        default:
            switch basis {
            case .profile: return .profileHTML
            case .legacy: return .legacyScan
            case .client, .span, .unavailable: return nil
            }
        }
    }

    public var effectiveCoverage: EvidenceCoverage {
        coverage ?? EvidenceCoverage.inferred(source: reportSource, basis: basis, partial: partial)
    }
}

public extension BuildRecord {
    var durationLabel: String {
        context.basis == .unavailable ? "—" : DurationFormat.display(duration)
    }

    var eligible: Bool {
        outcome == .succeeded && !context.partial && !context.flags.contains("options omitted")
            && !context.flags.contains("dry run") && [.client, .span].contains(context.basis)
    }

    func differences(from other: BuildRecord) -> [String] {
        var changes: [String] = []
        if projectID != other.projectID || context.directory != other.context.directory { changes.append("project or working directory") }
        if requestedTasks != other.requestedTasks || context.exclusions != other.context.exclusions { changes.append("tasks or exclusions") }
        if context.basis != other.context.basis { changes.append("timing basis") }
        if context.flags != other.context.flags { changes.append("build options") }
        if gradleVersion != other.gradleVersion { changes.append("Gradle version") }
        if context.jdk != other.context.jdk { changes.append("JDK") }
        if context.workers != other.context.workers { changes.append("worker limit") }
        if gitBranch != other.gitBranch { changes.append("branch") }
        return changes
    }

    func previous(in runs: [BuildRecord]) -> BuildRecord? {
        guard !context.partial, !context.flags.contains("options omitted") else { return nil }
        return runs.filter { $0.startedAt < startedAt && $0.eligible && differences(from: $0).isEmpty }
            .max { $0.startedAt < $1.startedAt }
    }
}

public struct TaskTiming: Sendable {
    public let ordered: [ProfileTask]
    public let work: TimeInterval
    public let busy: TimeInterval
    public let span: TimeInterval
    public let first: TimeInterval

    public init(_ tasks: [ProfileTask]) {
        ordered = tasks.filter { $0.startOffset != nil }.sorted { ($0.startOffset ?? 0) < ($1.startOffset ?? 0) }
        first = ordered.first?.startOffset ?? 0
        var end = first
        var union = 0.0
        for task in ordered {
            let start = task.startOffset ?? 0
            union += max(0, start + task.duration - max(start, end))
            end = max(end, start + task.duration)
        }
        work = ordered.reduce(0) { $0 + $1.duration }
        busy = union
        span = end - first
    }
}

public struct TaskSample: Identifiable, Sendable {
    public let id: UUID
    public let date: Date
    public let duration: Double
    public let result: TaskResult
}
