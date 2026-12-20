import Foundation

public struct JUnitReport: Sendable {
    public struct Entry: Identifiable, Sendable {
        public enum Outcome: String, Sendable {
            case passed = "Passed"
            case failed = "Failed"
            case recovered = "Passed on retry"
            case skipped = "Skipped"
        }

        public let id: Int
        public let name: String
        public let suite: String?
        public let duration: TimeInterval?
        public let outcome: Outcome
        public let retries: Int

        public var qualifiedName: String {
            [suite, name].compactMap { $0 }.joined(separator: ".")
        }
    }

    public let entries: [Entry]
    public let failed: Int
    public let skipped: Int
    public let recovered: Int
    public var passed: Int { entries.count - failed - skipped - recovered }
    public let hasRepeatedNames: Bool

    init(entries: [Entry]) {
        self.entries = entries
        failed = entries.count { $0.outcome == .failed }
        skipped = entries.count { $0.outcome == .skipped }
        recovered = entries.count { $0.outcome == .recovered }
        var names = Set<String>()
        hasRepeatedNames = entries.contains { !names.insert($0.qualifiedName).inserted }
    }
}
