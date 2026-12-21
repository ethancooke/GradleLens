import Foundation

public enum TestAttemptOutcome: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    case passed
    case failed
    case skipped
    case unknown

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .passed: "Passed"
        case .failed: "Failed"
        case .skipped: "Skipped"
        case .unknown: "Unknown"
        }
    }
}

public enum TestRetryEvidence: String, Codable, Hashable, Sendable, CaseIterable {
    case none
    case confirmed
    case ambiguous

    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        switch value {
        case "confirmedAttempt": self = .confirmed
        case "none": self = .none
        // Older SQLite snapshots and portable scans used "confirmed" for a task setting.
        default: self = .ambiguous
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(self == .confirmed ? "confirmedAttempt" : rawValue)
    }
}

public struct TestAttemptRecord: Identifiable, Hashable, Codable, Sendable {
    public let taskPath: String
    public let suiteName: String
    public let className: String
    public let testName: String
    public let attempt: Int
    public let outcome: TestAttemptOutcome
    public let duration: TimeInterval
    public let startOffset: TimeInterval?
    public let failureCount: Int
    public let retryEvidence: TestRetryEvidence

    public init(
        taskPath: String,
        suiteName: String,
        className: String,
        testName: String,
        attempt: Int = 1,
        outcome: TestAttemptOutcome,
        duration: TimeInterval,
        startOffset: TimeInterval? = nil,
        failureCount: Int = 0,
        retryEvidence: TestRetryEvidence = .none
    ) {
        self.taskPath = taskPath
        self.suiteName = suiteName
        self.className = className
        self.testName = testName
        self.attempt = max(1, attempt)
        self.outcome = outcome
        self.duration = max(0, duration.isFinite ? duration : 0)
        self.startOffset = startOffset.flatMap { $0.isFinite ? $0 : nil }
        self.failureCount = max(0, failureCount)
        self.retryEvidence = retryEvidence
    }

    private enum CodingKeys: String, CodingKey {
        case taskPath
        case suiteName
        case className
        case testName
        case attempt
        case outcome
        case duration
        case startOffset
        case failureCount
        case retryEvidence
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let taskPath = try container.decode(String.self, forKey: .taskPath)
        let suiteName = try container.decode(String.self, forKey: .suiteName)
        let className = try container.decode(String.self, forKey: .className)
        let testName = try container.decode(String.self, forKey: .testName)
        let attempt = try container.decode(Int.self, forKey: .attempt)
        let outcome = try container.decode(TestAttemptOutcome.self, forKey: .outcome)
        let duration = try container.decode(TimeInterval.self, forKey: .duration)
        let startOffset = try container.decodeIfPresent(TimeInterval.self, forKey: .startOffset)
        let failureCount = try container.decode(Int.self, forKey: .failureCount)
        let retryEvidence = try container.decodeIfPresent(TestRetryEvidence.self, forKey: .retryEvidence) ?? .none
        self.init(
            taskPath: taskPath,
            suiteName: suiteName,
            className: className,
            testName: testName,
            attempt: attempt,
            outcome: outcome,
            duration: duration,
            startOffset: startOffset,
            failureCount: failureCount,
            retryEvidence: retryEvidence
        )
    }

    public var id: String {
        "\(taskPath)#\(suiteName)#\(className)#\(testName)#\(attempt)"
    }

    public var caseKey: String {
        "\(taskPath)#\(suiteName)#\(className)#\(testName)"
    }

    public var legacyCaseKey: String {
        "\(taskPath)#\(className)#\(testName)"
    }

    public var modulePath: String {
        let trimmed = taskPath.hasPrefix(":") ? String(taskPath.dropFirst()) : taskPath
        let parts = trimmed.split(separator: ":")
        guard parts.count > 1 else { return ":" }
        return ":" + parts.dropLast().joined(separator: ":")
    }
}
