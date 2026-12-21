import Foundation

public enum EvidenceSource: String, Codable, Hashable, Sendable, CaseIterable {
    case consoleLog = "Console log"
    case runFlags = "Run flags"
    case collector = "Collector"
    case none = "None"
}

public enum ConfigurationCacheState: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    case reused = "Reused"
    case stored = "Stored"
    case invalidated = "Invalidated"
    case enabled = "Enabled (verdict unrecorded)"
    case disabled = "Disabled"
    case unknown = "Unknown"

    public var id: String { rawValue }

    public var badgeLabel: String {
        switch self {
        case .reused: "Reused"
        case .stored: "Stored"
        case .invalidated: "Invalidated"
        case .enabled: "Enabled"
        case .disabled: "Disabled"
        case .unknown: "Unknown"
        }
    }
}

public enum ConfigurationCacheInvalidationReason: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    case fileChanged = "Tracked file changed"
    case fileSystemEntryChanged = "Tracked file-system entry changed"
    case gradlePropertyChanged = "Tracked Gradle property changed"
    case systemPropertyChanged = "Tracked system property changed"
    case environmentVariableChanged = "Tracked environment variable changed"
    case buildLogicChanged = "Build logic or classpath changed"
    case taskSetChanged = "Requested task set changed"
    case otherRecordedReason = "Other recorded invalidation reason"

    public var id: String { rawValue }

    static func classify(detail: Substring) -> Self {
        let lower = detail.trimmingCharacters(in: .whitespaces).lowercased()
        if lower.hasPrefix("gradle property '")
            || lower.hasPrefix("value of gradle property '")
            || lower.hasPrefix("the set of gradle properties")
        {
            return .gradlePropertyChanged
        }
        if lower.hasPrefix("system property '")
            || lower.hasPrefix("value of system property '")
            || lower.hasPrefix("the set of system properties")
        {
            return .systemPropertyChanged
        }
        if lower.hasPrefix("environment variable '")
            || lower.hasPrefix("value of environment variable '")
            || lower.hasPrefix("the set of environment variables")
        {
            return .environmentVariableChanged
        }
        if lower.hasPrefix("file-system entry '")
            || lower.hasPrefix("the set of files in directory '")
            || lower.hasPrefix("directory '")
        {
            return .fileSystemEntryChanged
        }
        if lower.hasPrefix("file '") {
            return .fileChanged
        }
        if lower.hasPrefix("build logic classpath")
            || lower.hasPrefix("classpath ")
            || lower.hasPrefix("init script '")
            || lower.hasPrefix("script '")
            || lower.hasPrefix("build script '")
            || lower.hasPrefix("settings file '")
            || lower.hasPrefix("plugin '")
            || lower.hasPrefix("gradle version ")
            || lower.hasPrefix("the build logic")
        {
            return .buildLogicChanged
        }
        if lower.hasPrefix("the set of tasks")
            || lower.hasPrefix("requested tasks")
            || lower.hasPrefix("task '")
        {
            return .taskSetChanged
        }
        return .otherRecordedReason
    }
}

public struct ConfigurationCacheDiagnosis: Hashable, Codable, Sendable {
    public let state: ConfigurationCacheState
    public let invalidationReason: ConfigurationCacheInvalidationReason?
    public let evidenceSource: EvidenceSource
    public let coverage: EvidenceState
    public let lineNumbers: [Int]
    public let explanation: String

    public init(
        state: ConfigurationCacheState,
        invalidationReason: ConfigurationCacheInvalidationReason? = nil,
        evidenceSource: EvidenceSource,
        coverage: EvidenceState,
        lineNumbers: [Int] = [],
        explanation: String
    ) {
        self.state = state
        // Keep invalidation reasons strictly tied to confirmed invalidation evidence.
        self.invalidationReason = state == .invalidated ? invalidationReason : nil
        self.evidenceSource = evidenceSource
        self.coverage = coverage
        self.lineNumbers = Array(Set(lineNumbers)).filter { $0 > 0 }.sorted()
        self.explanation = explanation
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedState = try container.decode(ConfigurationCacheState.self, forKey: .state)
        let decodedReason = try container.decodeIfPresent(
            ConfigurationCacheInvalidationReason.self,
            forKey: .invalidationReason
        )
        let decodedSource = try container.decode(EvidenceSource.self, forKey: .evidenceSource)
        let decodedCoverage = try container.decode(EvidenceState.self, forKey: .coverage)
        let decodedLines = try container.decodeIfPresent([Int].self, forKey: .lineNumbers) ?? []
        let decodedExplanation = try container.decode(String.self, forKey: .explanation)
        self.init(
            state: decodedState,
            invalidationReason: decodedReason,
            evidenceSource: decodedSource,
            coverage: decodedCoverage,
            lineNumbers: decodedLines,
            explanation: decodedExplanation
        )
    }

    public var hasRecordedInvalidationReason: Bool {
        state == .invalidated && invalidationReason != nil
    }

    public static let unknown = ConfigurationCacheDiagnosis(
        state: .unknown,
        evidenceSource: .none,
        coverage: .missing,
        explanation: "No configuration-cache flag or verdict was recorded for this run."
    )

    public static func from(record: BuildRecord) -> Self {
        let flags = Set(record.context.flags)
        let hasEnabled = flags.contains("configuration cache")
        let hasDisabled = flags.contains("no configuration cache")

        if hasEnabled && hasDisabled {
            return ConfigurationCacheDiagnosis(
                state: .unknown,
                evidenceSource: .runFlags,
                coverage: .partial,
                explanation: "Conflicting configuration-cache flags were recorded on this run."
            )
        }
        if hasDisabled {
            return ConfigurationCacheDiagnosis(
                state: .disabled,
                evidenceSource: .runFlags,
                coverage: .disabled,
                explanation: "Configuration cache was explicitly disabled for this run."
            )
        }
        if hasEnabled {
            return ConfigurationCacheDiagnosis(
                state: .enabled,
                evidenceSource: .runFlags,
                coverage: .partial,
                explanation: "Configuration cache was enabled on this run, but the final verdict (stored, reused, or invalidated) was not recorded."
            )
        }
        return .unknown
    }

    public static func from(consoleText: String, record: BuildRecord? = nil) -> Self {
        let normalized = consoleText
            .replacingOccurrences(of: #"\x1B\[[0-9;?]*[ -/]*[@-~]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")

        let noEntryPrefix = "Calculating task graph as no cached configuration is available for tasks: "
        let invalidatedPrefix = "Calculating task graph as configuration cache cannot be reused because "

        var sawReusingHeader = false
        var sawEntryReused = false
        var sawEntryStored = false
        var sawNoEntry = false
        var invalidationReasons: [ConfigurationCacheInvalidationReason] = []
        var lineNumbers: [Int] = []

        for (index, rawLine) in lines.enumerated() {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            let lineNumber = index + 1

            if line == "Reusing configuration cache." {
                sawReusingHeader = true
                lineNumbers.append(lineNumber)
            } else if line == "Configuration cache entry reused." {
                sawEntryReused = true
                lineNumbers.append(lineNumber)
            } else if line == "Configuration cache entry stored." {
                sawEntryStored = true
                lineNumbers.append(lineNumber)
            } else if line.hasPrefix(noEntryPrefix) {
                sawNoEntry = true
                lineNumbers.append(lineNumber)
            } else if line.hasPrefix(invalidatedPrefix) {
                // Only keep the allowlisted category; never retain raw paths, property names, or values.
                let detail = line.dropFirst(invalidatedPrefix.count)
                invalidationReasons.append(ConfigurationCacheInvalidationReason.classify(detail: detail))
                lineNumbers.append(lineNumber)
            }
        }

        let sawReused = sawReusingHeader || sawEntryReused
        let sawInvalidated = !invalidationReasons.isEmpty
        let sawAny = sawReused || sawEntryStored || sawNoEntry || sawInvalidated

        guard sawAny else {
            return record.map(Self.from(record:)) ?? .unknown
        }

        let hasVerdictConflict =
            (sawReused && (sawEntryStored || sawNoEntry || sawInvalidated))
            || (sawNoEntry && sawInvalidated)
            || (Set(invalidationReasons).count > 1)

        if hasVerdictConflict {
            return ConfigurationCacheDiagnosis(
                state: .unknown,
                evidenceSource: .consoleLog,
                coverage: .partial,
                lineNumbers: lineNumbers,
                explanation: "Conflicting configuration-cache messages appeared in the console log, so no single verdict could be confirmed."
            )
        }

        if sawReused {
            return ConfigurationCacheDiagnosis(
                state: .reused,
                evidenceSource: .consoleLog,
                coverage: sawEntryReused ? .observed : .partial,
                lineNumbers: lineNumbers,
                explanation: sawEntryReused
                    ? "Gradle reused the configuration cache entry for this build. Tasks can still execute when their inputs change."
                    : "Gradle began reusing the configuration cache, but the final entry verdict was not recorded in this log."
            )
        }

        if sawInvalidated {
            let reason = invalidationReasons[0]
            return ConfigurationCacheDiagnosis(
                state: .invalidated,
                invalidationReason: reason,
                evidenceSource: .consoleLog,
                coverage: sawEntryStored ? .observed : .partial,
                lineNumbers: lineNumbers,
                explanation: sawEntryStored
                    ? "Gradle invalidated the configuration cache and stored a new entry after a recorded invalidation reason."
                    : "Gradle could not reuse the configuration cache after a recorded invalidation reason. No store confirmation appeared in this log."
            )
        }

        if sawNoEntry {
            if sawEntryStored {
                return ConfigurationCacheDiagnosis(
                    state: .stored,
                    evidenceSource: .consoleLog,
                    coverage: .observed,
                    lineNumbers: lineNumbers,
                    explanation: "No cached configuration entry existed for the requested tasks, so Gradle computed and stored a new entry."
                )
            }
            return ConfigurationCacheDiagnosis(
                state: .enabled,
                evidenceSource: .consoleLog,
                coverage: .partial,
                lineNumbers: lineNumbers,
                explanation: "Configuration cache was active with no prior entry, but no final store confirmation appeared in this log."
            )
        }

        return ConfigurationCacheDiagnosis(
            state: .stored,
            evidenceSource: .consoleLog,
            coverage: .observed,
            lineNumbers: lineNumbers,
            explanation: "Gradle stored a configuration cache entry. No prior invalidation reason was recorded in this log."
        )
    }
}

public struct ConfigurationCacheSequenceComparison: Hashable, Codable, Sendable {
    public enum Transition: String, Codable, Hashable, Sendable, CaseIterable {
        case stayedReused = "Stayed reused"
        case becameReused = "Became reused"
        case becameInvalidated = "Became invalidated"
        case becameStored = "Stored new entry"
        case verdictUnconfirmed = "Verdict unconfirmed"
        case disabledOrUnknown = "Disabled or unknown"
        case unchanged = "Unchanged"
    }

    public let baseline: ConfigurationCacheDiagnosis
    public let candidate: ConfigurationCacheDiagnosis
    public let transition: Transition
    public let summary: String

    public init(baseline: ConfigurationCacheDiagnosis, candidate: ConfigurationCacheDiagnosis) {
        self.baseline = baseline
        self.candidate = candidate

        switch (baseline.state, candidate.state) {
        case (.reused, .reused):
            transition = .stayedReused
            summary = "Both runs reused the configuration cache."
        case (.stored, .reused), (.invalidated, .reused), (.enabled, .reused):
            transition = .becameReused
            summary = "Configuration cache moved from \(baseline.state.badgeLabel.lowercased()) to reused."
        case (_, .invalidated):
            transition = .becameInvalidated
            if let reason = candidate.invalidationReason {
                summary = "Configuration cache was invalidated in the later run: \(reason.rawValue)."
            } else {
                summary = "Configuration cache was invalidated in the later run, with no recorded reason category."
            }
        case (.disabled, _), (_, .disabled), (.unknown, _), (_, .unknown):
            transition = .disabledOrUnknown
            summary = "One or both runs lack a confirmed active configuration-cache verdict (\(baseline.state.badgeLabel) to \(candidate.state.badgeLabel))."
        case (.enabled, .enabled):
            transition = .verdictUnconfirmed
            summary = "Configuration cache was enabled on both runs, but reuse could not be confirmed from option flags alone."
        case (.reused, .stored), (.enabled, .stored), (.invalidated, .stored):
            transition = .becameStored
            summary = "The later run stored a configuration cache entry without a recorded invalidation reason."
        case (.stored, .stored):
            transition = .unchanged
            summary = "Both runs stored a configuration cache entry without confirmed reuse."
        case (.stored, .enabled), (.reused, .enabled), (.invalidated, .enabled):
            transition = .verdictUnconfirmed
            summary = "The later run recorded that configuration cache was enabled, but its final verdict was not recorded."
        }
    }
}
