import Foundation

public enum ReportContract {
    public static let legacySchemaVersion = 1
    public static let workSchemaVersion = 2
    public static let clientSchemaVersion = 3
    public static let supportedSchemaVersions: Set<Int> = [
        legacySchemaVersion,
        workSchemaVersion,
        clientSchemaVersion,
    ]
    public static let collectorVersion = "0.3.0"
    public static let indexStampVersion = 4

    public static func validCollectorVersion(_ value: String) -> Bool {
        value.count <= 32
            && value.range(
                of: #"^[0-9]+(?:\.[0-9]+){1,2}(?:-[A-Za-z0-9.-]{1,24})?\z"#,
                options: .regularExpression
            ) != nil
    }
}

public enum ReportSource: String, Codable, Hashable, Sendable {
    case automatic = "Automatic capture"
    case launcher = "Launcher capture"
    case legacyScan = "Legacy scan"
    case profileHTML = "HTML profile"

    public var isCurrentCapture: Bool {
        self == .automatic || self == .launcher
    }

    public var hasRunIdentity: Bool {
        isCurrentCapture
    }
}

public enum EvidenceState: String, Codable, Hashable, Sendable {
    case missing = "Missing"
    case disabled = "Disabled"
    case partial = "Partial"
    case empty = "Observed empty"
    case observed = "Observed"

    public var isObserved: Bool {
        self == .observed || self == .empty
    }
}

public struct EvidenceCoverage: Hashable, Codable, Sendable {
    public var clientTiming: EvidenceState
    public var tasks: EvidenceState
    public var trace: EvidenceState
    public var configuration: EvidenceState
    public var tests: EvidenceState
    public var dependencies: EvidenceState

    public init(
        clientTiming: EvidenceState = .missing,
        tasks: EvidenceState = .missing,
        trace: EvidenceState = .missing,
        configuration: EvidenceState = .missing,
        tests: EvidenceState = .missing,
        dependencies: EvidenceState = .missing
    ) {
        self.clientTiming = clientTiming
        self.tasks = tasks
        self.trace = trace
        self.configuration = configuration
        self.tests = tests
        self.dependencies = dependencies
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        clientTiming = try container.decodeIfPresent(EvidenceState.self, forKey: .clientTiming) ?? .missing
        tasks = try container.decodeIfPresent(EvidenceState.self, forKey: .tasks) ?? .missing
        trace = try container.decodeIfPresent(EvidenceState.self, forKey: .trace) ?? .missing
        configuration = try container.decodeIfPresent(EvidenceState.self, forKey: .configuration) ?? .missing
        tests = try container.decodeIfPresent(EvidenceState.self, forKey: .tests) ?? .missing
        dependencies = try container.decodeIfPresent(EvidenceState.self, forKey: .dependencies) ?? .missing
    }

    public static func inferred(source: ReportSource?, basis: TimingBasis, partial: Bool) -> EvidenceCoverage {
        switch source {
        case .launcher:
            return EvidenceCoverage(
                clientTiming: partial ? .partial : .observed,
                tasks: partial ? .partial : .observed,
                trace: .missing
            )
        case .automatic:
            return EvidenceCoverage(
                clientTiming: .missing,
                tasks: (partial || basis == .unavailable) ? .partial : .observed,
                trace: .disabled
            )
        case .legacyScan, .profileHTML, nil:
            return EvidenceCoverage()
        }
    }
}
