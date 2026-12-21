import Foundation

public struct ResolutionTimingEntry: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let configurationPath: String
    public let modulePath: String
    public let configurationName: String
    public let phase: ResolutionPhase
    public let duration: TimeInterval
    public let edgeCount: Int?

    public init(
        configurationPath: String,
        phase: ResolutionPhase,
        duration: TimeInterval,
        edgeCount: Int? = nil,
        modulePath: String? = nil,
        configurationName: String? = nil
    ) {
        let split = Self.splitConfigurationPath(configurationPath)
        self.configurationPath = configurationPath
        self.modulePath = modulePath ?? split.modulePath
        self.configurationName = configurationName ?? split.configurationName
        self.phase = phase
        self.duration = (duration.isFinite && duration >= 0) ? duration : 0
        self.edgeCount = edgeCount.flatMap { $0 >= 0 ? $0 : nil }
        self.id = "\(configurationPath)#\(phase.rawValue)"
    }

    public static func splitConfigurationPath(_ configurationPath: String) -> (modulePath: String, configurationName: String) {
        let trimmed = configurationPath.hasPrefix(":") ? String(configurationPath.dropFirst()) : configurationPath
        let parts = trimmed.split(separator: ":")
        guard parts.count > 1, let last = parts.last else {
            let name = parts.last.map(String.init) ?? configurationPath
            return (":", name)
        }
        return (":" + parts.dropLast().joined(separator: ":"), String(last))
    }

    public static func sortSlowestFirst(_ entries: [ResolutionTimingEntry]) -> [ResolutionTimingEntry] {
        entries.sorted { lhs, rhs in
            if lhs.duration != rhs.duration {
                return lhs.duration > rhs.duration
            }
            if lhs.configurationPath != rhs.configurationPath {
                return lhs.configurationPath < rhs.configurationPath
            }
            return lhs.phase.rawValue < rhs.phase.rawValue
        }
    }
}

public struct PhaseReconciliation: Hashable, Sendable {
    public static let doubleCountingTolerance: TimeInterval = 1e-6

    public let configurationPhaseDuration: TimeInterval?
    public let configurationResolutionDuration: TimeInterval
    public let rawConfigurationResolutionDuration: TimeInterval
    public let configurationResolutionClamped: Bool
    public let nonResolutionConfigurationDuration: TimeInterval?

    public let taskExecutionPhaseDuration: TimeInterval?
    public let executionResolutionDuration: TimeInterval
    public let rawExecutionResolutionDuration: TimeInterval
    public let executionResolutionClamped: Bool
    public let nonResolutionTaskExecutionDuration: TimeInterval?

    public let unknownPhaseResolutionDuration: TimeInterval
    public let doubleCountingPreventedNote: String
    public let wallClockTotal: TimeInterval?

    public init(
        configurationPhaseDuration: TimeInterval?,
        rawConfigurationResolutionDuration: TimeInterval,
        taskExecutionPhaseDuration: TimeInterval?,
        rawExecutionResolutionDuration: TimeInterval,
        unknownPhaseResolutionDuration: TimeInterval
    ) {
        let safeConfigPhase = Self.validNonNegative(configurationPhaseDuration)
        let safeTaskPhase = Self.validNonNegative(taskExecutionPhaseDuration)
        let safeRawConfigRes = Self.validNonNegative(rawConfigurationResolutionDuration) ?? 0
        let safeRawExecRes = Self.validNonNegative(rawExecutionResolutionDuration) ?? 0
        let safeUnknownRes = Self.validNonNegative(unknownPhaseResolutionDuration) ?? 0

        self.configurationPhaseDuration = safeConfigPhase
        self.rawConfigurationResolutionDuration = safeRawConfigRes
        if let safeConfigPhase {
            let clamped = min(safeRawConfigRes, safeConfigPhase)
            self.configurationResolutionDuration = clamped
            self.configurationResolutionClamped = safeRawConfigRes > safeConfigPhase + Self.doubleCountingTolerance
            self.nonResolutionConfigurationDuration = max(0, safeConfigPhase - clamped)
        } else {
            self.configurationResolutionDuration = safeRawConfigRes
            self.configurationResolutionClamped = false
            self.nonResolutionConfigurationDuration = nil
        }

        self.taskExecutionPhaseDuration = safeTaskPhase
        self.rawExecutionResolutionDuration = safeRawExecRes
        if let safeTaskPhase {
            let clamped = min(safeRawExecRes, safeTaskPhase)
            self.executionResolutionDuration = clamped
            self.executionResolutionClamped = safeRawExecRes > safeTaskPhase + Self.doubleCountingTolerance
            self.nonResolutionTaskExecutionDuration = max(0, safeTaskPhase - clamped)
        } else {
            self.executionResolutionDuration = safeRawExecRes
            self.executionResolutionClamped = false
            self.nonResolutionTaskExecutionDuration = nil
        }

        self.unknownPhaseResolutionDuration = safeUnknownRes

        if safeConfigPhase != nil || safeTaskPhase != nil {
            self.wallClockTotal = (safeConfigPhase ?? 0) + (safeTaskPhase ?? 0)
        } else {
            self.wallClockTotal = nil
        }

        if safeUnknownRes > 0 {
            self.doubleCountingPreventedNote = "Resolution timings are nested subsets of configuration/project evaluation or task execution and are never added on top of wall-clock phase totals. Unclassified entries cannot be attributed to a single phase without phase-tagged capture."
        } else {
            self.doubleCountingPreventedNote = "Configuration-time resolution is nested inside configuration/project evaluation, and execution-time resolution is nested inside task execution. Neither is added on top of wall-clock phase totals."
        }
    }

    private static func validNonNegative(_ value: TimeInterval?) -> TimeInterval? {
        guard let value, value.isFinite, value >= 0 else { return nil }
        return value
    }
}

public struct ResolutionProfile: Hashable, Codable, Sendable {
    public let coverage: EvidenceState
    public let source: String?
    public let entries: [ResolutionTimingEntry]
    public let configurationPhaseDuration: TimeInterval?
    public let taskExecutionPhaseDuration: TimeInterval?
    public let limitations: [String]

    public init(
        coverage: EvidenceState,
        source: String? = nil,
        entries: [ResolutionTimingEntry],
        configurationPhaseDuration: TimeInterval? = nil,
        taskExecutionPhaseDuration: TimeInterval? = nil,
        limitations: [String] = []
    ) {
        self.coverage = coverage
        self.source = source
        self.entries = ResolutionTimingEntry.sortSlowestFirst(entries)
        self.configurationPhaseDuration = configurationPhaseDuration.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        self.taskExecutionPhaseDuration = taskExecutionPhaseDuration.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        self.limitations = limitations
    }

    public var configurationEntries: [ResolutionTimingEntry] {
        entries.filter { $0.phase == .configuration }
    }

    public var executionEntries: [ResolutionTimingEntry] {
        entries.filter { $0.phase == .execution }
    }

    public var unknownPhaseEntries: [ResolutionTimingEntry] {
        entries.filter { $0.phase == .unknown }
    }

    public var configurationTimeTotal: TimeInterval {
        configurationEntries.reduce(0) { $0 + $1.duration }
    }

    public var executionTimeTotal: TimeInterval {
        executionEntries.reduce(0) { $0 + $1.duration }
    }

    public var unknownPhaseTotal: TimeInterval {
        unknownPhaseEntries.reduce(0) { $0 + $1.duration }
    }

    public var totalMeasuredResolution: TimeInterval {
        configurationTimeTotal + executionTimeTotal + unknownPhaseTotal
    }

    public func reconciliation(
        configurationEnvelope: TimeInterval? = nil,
        taskExecutionEnvelope: TimeInterval? = nil
    ) -> PhaseReconciliation {
        PhaseReconciliation(
            configurationPhaseDuration: configurationEnvelope ?? configurationPhaseDuration,
            rawConfigurationResolutionDuration: configurationTimeTotal,
            taskExecutionPhaseDuration: taskExecutionEnvelope ?? taskExecutionPhaseDuration,
            rawExecutionResolutionDuration: executionTimeTotal,
            unknownPhaseResolutionDuration: unknownPhaseTotal
        )
    }
}

public enum ResolutionProfileError: Error, LocalizedError, Equatable, Sendable {
    case unsupportedSchemaVersion(Int)
    case invalidDuration(configurationPath: String, value: Double)
    case invalidDurationField(field: String, value: Double)
    case invalidEdgeCount(configurationPath: String, value: Int)
    case malformedJSON(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedSchemaVersion(let version):
            "Unsupported resolution profile schema version \(version)."
        case .invalidDuration(let path, let value):
            "Invalid resolution duration \(value) for \(path)."
        case .invalidDurationField(let field, let value):
            "Invalid duration \(value) for \(field)."
        case .invalidEdgeCount(let path, let value):
            "Invalid edge count \(value) for \(path)."
        case .malformedJSON(let message):
            "Malformed resolution profile JSON: \(message)"
        }
    }
}

public enum ResolutionProfileParser: Sendable {
    public static let supportedSchemaVersion = 1

    private struct RawPayload: Decodable {
        let schemaVersion: Int?
        let coverage: String?
        let source: String?
        let configurationPhaseDuration: Double?
        let configurationPhaseDurationNs: Double?
        let taskExecutionPhaseDuration: Double?
        let taskExecutionPhaseDurationNs: Double?
        let entries: [RawEntry]?
        let limitations: [String]?
    }

    private struct RawEntry: Decodable {
        let configurationPath: String
        let modulePath: String?
        let configurationName: String?
        let phase: String?
        let duration: Double?
        let durationMs: Double?
        let durationNs: Double?
        let edgeCount: Int?
    }

    public static func parse(jsonData: Data) throws -> ResolutionProfile {
        let payload: RawPayload
        do {
            payload = try JSONDecoder().decode(RawPayload.self, from: jsonData)
        } catch {
            throw ResolutionProfileError.malformedJSON(error.localizedDescription)
        }

        if let version = payload.schemaVersion, version != supportedSchemaVersion {
            throw ResolutionProfileError.unsupportedSchemaVersion(version)
        }

        let configEnvelope = try resolveEnvelope(
            seconds: payload.configurationPhaseDuration,
            nanos: payload.configurationPhaseDurationNs,
            field: "configurationPhaseDuration"
        )
        let taskEnvelope = try resolveEnvelope(
            seconds: payload.taskExecutionPhaseDuration,
            nanos: payload.taskExecutionPhaseDurationNs,
            field: "taskExecutionPhaseDuration"
        )

        let rawEntries = payload.entries ?? []
        var aggregated: [String: ResolutionTimingEntry] = [:]
        for raw in rawEntries {
            let phase = parsePhase(raw.phase)
            let duration = try resolveDuration(raw)
            if let count = raw.edgeCount, count < 0 {
                throw ResolutionProfileError.invalidEdgeCount(configurationPath: raw.configurationPath, value: count)
            }
            let candidate = ResolutionTimingEntry(
                configurationPath: raw.configurationPath,
                phase: phase,
                duration: duration,
                edgeCount: raw.edgeCount,
                modulePath: raw.modulePath,
                configurationName: raw.configurationName
            )
            if let existing = aggregated[candidate.id] {
                let mergedEdgeCount: Int?
                if let a = existing.edgeCount, let b = candidate.edgeCount {
                    mergedEdgeCount = a + b
                } else {
                    mergedEdgeCount = existing.edgeCount ?? candidate.edgeCount
                }
                aggregated[candidate.id] = ResolutionTimingEntry(
                    configurationPath: existing.configurationPath,
                    phase: existing.phase,
                    duration: existing.duration + candidate.duration,
                    edgeCount: mergedEdgeCount,
                    modulePath: existing.modulePath,
                    configurationName: existing.configurationName
                )
            } else {
                aggregated[candidate.id] = candidate
            }
        }

        let entries = ResolutionTimingEntry.sortSlowestFirst(Array(aggregated.values))
        let coverage = parseCoverage(payload.coverage, entryCount: entries.count)
        return ResolutionProfile(
            coverage: coverage,
            source: payload.source,
            entries: entries,
            configurationPhaseDuration: configEnvelope,
            taskExecutionPhaseDuration: taskEnvelope,
            limitations: payload.limitations ?? []
        )
    }

    public static func from(graphs: [ResolvedConfigurationGraph]?) -> ResolutionProfile {
        guard let graphs else {
            return ResolutionProfile(
                coverage: .missing,
                source: "Resolved dependency graphs",
                entries: [],
                limitations: [
                    "No resolved dependency graphs were captured for this run (for example, configuration-cache reuse or capture disabled)."
                ]
            )
        }
        guard !graphs.isEmpty else {
            return ResolutionProfile(
                coverage: .empty,
                source: "Resolved dependency graphs",
                entries: [],
                limitations: [
                    "Observer ran and recorded zero resolved configurations."
                ]
            )
        }

        var timedEntries: [ResolutionTimingEntry] = []
        var missingDurationCount = 0
        var unknownPhaseCount = 0

        for graph in graphs {
            guard let duration = graph.duration, duration.isFinite, duration >= 0 else {
                missingDurationCount += 1
                continue
            }
            if graph.phase == .unknown {
                unknownPhaseCount += 1
            }
            timedEntries.append(
                ResolutionTimingEntry(
                    configurationPath: graph.configurationPath,
                    phase: graph.phase,
                    duration: duration,
                    edgeCount: graph.edges.count,
                    modulePath: graph.modulePath,
                    configurationName: graph.configurationName
                )
            )
        }

        guard !timedEntries.isEmpty else {
            return ResolutionProfile(
                coverage: .missing,
                source: "Resolved dependency graphs",
                entries: [],
                limitations: [
                    "Resolved dependency graphs were captured without resolution durations."
                ]
            )
        }

        var limitations: [String] = []
        let coverage: EvidenceState
        if missingDurationCount > 0 {
            coverage = .partial
            limitations.append("\(missingDurationCount) of \(graphs.count) resolved configurations did not include a timing measurement.")
        } else {
            coverage = .observed
        }
        if unknownPhaseCount > 0 {
            limitations.append("\(unknownPhaseCount) timed configuration(s) did not record whether resolution occurred at configuration time or execution time.")
        }

        return ResolutionProfile(
            coverage: coverage,
            source: "Resolved dependency graphs",
            entries: timedEntries,
            limitations: limitations
        )
    }

    public static func from(profileReport: ProfileReport) -> ResolutionProfile {
        let filtered = profileReport.dependencyResolution.filter { item in
            let trimmed = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return !trimmed.isEmpty
                && trimmed != "All dependencies"
                && trimmed != "(total)"
                && item.duration.isFinite
                && item.duration >= 0
        }

        let configEnvelope = profileReport.summary.available.map {
            $0.contains("Configuring Projects") ? profileReport.summary.configuringProjects : nil
        } ?? (profileReport.summary.configuringProjects > 0 ? profileReport.summary.configuringProjects : nil)

        let taskEnvelope = profileReport.summary.available.map {
            $0.contains("Task Execution") ? profileReport.summary.taskExecution : nil
        } ?? (profileReport.summary.taskExecution > 0 ? profileReport.summary.taskExecution : nil)

        guard !filtered.isEmpty else {
            return ResolutionProfile(
                coverage: .empty,
                source: "HTML profile",
                entries: [],
                configurationPhaseDuration: configEnvelope,
                taskExecutionPhaseDuration: taskEnvelope,
                limitations: [
                    "The Gradle HTML profile recorded zero per-configuration dependency resolution entries."
                ]
            )
        }

        let entries = filtered.map { item in
            ResolutionTimingEntry(
                configurationPath: item.name,
                phase: .unknown,
                duration: item.duration,
                edgeCount: nil
            )
        }

        return ResolutionProfile(
            coverage: .partial,
            source: "HTML profile",
            entries: entries,
            configurationPhaseDuration: configEnvelope,
            taskExecutionPhaseDuration: taskEnvelope,
            limitations: [
                "Gradle HTML --profile reports per-configuration dependency resolution durations without distinguishing configuration-time from execution-time resolution. All entries are recorded under Unknown phase."
            ]
        )
    }

    private static func resolveEnvelope(seconds: Double?, nanos: Double?, field: String) throws -> TimeInterval? {
        if let seconds {
            guard seconds.isFinite, seconds >= 0 else {
                throw ResolutionProfileError.invalidDurationField(field: field, value: seconds)
            }
            return seconds
        }
        if let nanos {
            guard nanos.isFinite, nanos >= 0 else {
                throw ResolutionProfileError.invalidDurationField(field: field, value: nanos)
            }
            return nanos / 1_000_000_000.0
        }
        return nil
    }

    private static func resolveDuration(_ entry: RawEntry) throws -> TimeInterval {
        if let duration = entry.duration {
            guard duration.isFinite, duration >= 0 else {
                throw ResolutionProfileError.invalidDuration(configurationPath: entry.configurationPath, value: duration)
            }
            return duration
        }
        if let durationNs = entry.durationNs {
            guard durationNs.isFinite, durationNs >= 0 else {
                throw ResolutionProfileError.invalidDuration(configurationPath: entry.configurationPath, value: durationNs)
            }
            return durationNs / 1_000_000_000.0
        }
        if let durationMs = entry.durationMs {
            guard durationMs.isFinite, durationMs >= 0 else {
                throw ResolutionProfileError.invalidDuration(configurationPath: entry.configurationPath, value: durationMs)
            }
            return durationMs / 1_000.0
        }
        throw ResolutionProfileError.malformedJSON("Missing duration for \(entry.configurationPath).")
    }

    private static func parsePhase(_ raw: String?) -> ResolutionPhase {
        guard let raw else { return .unknown }
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "configuration", "config": return .configuration
        case "execution", "exec": return .execution
        default: return .unknown
        }
    }

    private static func parseCoverage(_ raw: String?, entryCount: Int) -> EvidenceState {
        guard let raw else {
            return entryCount == 0 ? .empty : .observed
        }
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "observed": return .observed
        case "observed empty", "empty": return .empty
        case "partial": return .partial
        case "disabled": return .disabled
        case "missing": return .missing
        default: return entryCount == 0 ? .empty : .observed
        }
    }
}
