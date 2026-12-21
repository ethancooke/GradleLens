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

    public init(
        taskPath: String,
        suiteName: String,
        className: String,
        testName: String,
        attempt: Int = 1,
        outcome: TestAttemptOutcome,
        duration: TimeInterval,
        startOffset: TimeInterval? = nil,
        failureCount: Int = 0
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
    }

    public var id: String {
        "\(taskPath)#\(className)#\(testName)#\(attempt)"
    }

    public var caseKey: String {
        "\(taskPath)#\(className)#\(testName)"
    }

    public var modulePath: String {
        let trimmed = taskPath.hasPrefix(":") ? String(taskPath.dropFirst()) : taskPath
        let parts = trimmed.split(separator: ":")
        guard parts.count > 1 else { return ":" }
        return ":" + parts.dropLast().joined(separator: ":")
    }
}
