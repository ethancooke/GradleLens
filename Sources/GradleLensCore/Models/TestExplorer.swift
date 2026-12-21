import Foundation

public enum TestExplorerOutcomeFilter: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    case all
    case failed
    case passedOnRetry
    case passed
    case skipped

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .all: "All"
        case .failed: "Failed"
        case .passedOnRetry: "Passed on retry"
        case .passed: "Passed"
        case .skipped: "Skipped"
        }
    }
}

public enum TestExplorerSortOrder: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    case failuresFirstThenDuration
    case durationDescending
    case durationAscending
    case nameAscending

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .failuresFirstThenDuration: "Failures first"
        case .durationDescending: "Slowest"
        case .durationAscending: "Fastest"
        case .nameAscending: "Name"
        }
    }
}

public struct TestCaseSummary: Identifiable, Hashable, Sendable {
    public let id: String
    public let taskPath: String
    public let modulePath: String
    public let suiteName: String
    public let className: String
    public let testName: String
    public let attempts: [TestAttemptRecord]
    public let finalOutcome: TestAttemptOutcome
    public let passedOnRetry: Bool
    public let hasAmbiguousRepeat: Bool
    public let totalDuration: TimeInterval
    public let maxAttemptDuration: TimeInterval
    public let failedAttemptCount: Int

    public init?(attempts: [TestAttemptRecord]) {
        guard !attempts.isEmpty else { return nil }
        let ordered = attempts.sorted { lhs, rhs in
            if lhs.attempt != rhs.attempt {
                return lhs.attempt < rhs.attempt
            }
            switch (lhs.startOffset, rhs.startOffset) {
            case let (left?, right?) where left != right:
                return left < right
            default:
                return lhs.id < rhs.id
            }
        }
        let first = ordered[0]
        let last = ordered[ordered.count - 1]
        let hasConfirmedRetry = ordered.count > 1
            && first.attempt == 1
            && zip(ordered, ordered.dropFirst()).allSatisfy { previous, next in
                previous.outcome == .failed && next.retryEvidence == .confirmed
                    && next.attempt > 1 && next.attempt - 1 == previous.attempt
            }
        let hasAmbiguousRepeat = ordered.count > 1 && !hasConfirmedRetry
        let finalOutcome: TestAttemptOutcome
        if hasAmbiguousRepeat {
            if ordered.contains(where: { $0.outcome == .failed }) {
                finalOutcome = .failed
            } else if ordered.contains(where: { $0.outcome == .unknown }) {
                finalOutcome = .unknown
            } else {
                finalOutcome = last.outcome
            }
        } else {
            finalOutcome = last.outcome
        }
        let passedOnRetry = hasConfirmedRetry
            && ordered.dropLast().contains(where: { $0.outcome == .failed })
            && finalOutcome == .passed

        self.id = first.caseKey
        self.taskPath = first.taskPath
        self.modulePath = first.modulePath
        self.suiteName = first.suiteName
        self.className = first.className
        self.testName = first.testName
        self.attempts = ordered
        self.finalOutcome = finalOutcome
        self.passedOnRetry = passedOnRetry
        self.hasAmbiguousRepeat = hasAmbiguousRepeat
        self.totalDuration = ordered.reduce(0) { $0 + $1.duration }
        self.maxAttemptDuration = ordered.map(\.duration).max() ?? 0
        self.failedAttemptCount = ordered.reduce(0) { $0 + ($1.outcome == .failed ? 1 : 0) }
    }

    public var caseKey: String { id }
    public var displayName: String { "\(className).\(testName)" }
    public var attemptCount: Int { attempts.count }

    public func matches(outcome filter: TestExplorerOutcomeFilter) -> Bool {
        switch filter {
        case .all:
            true
        case .failed:
            finalOutcome == .failed
        case .passedOnRetry:
            passedOnRetry
        case .passed:
            finalOutcome == .passed && !passedOnRetry
        case .skipped:
            finalOutcome == .skipped
        }
    }

    public static func summarize(_ records: [TestAttemptRecord]) -> [TestCaseSummary] {
        // Key strictly by caseKey (taskPath#suiteName#className#testName) so identical
        // method names in different modules, tasks, or suites never merge.
        let grouped = Dictionary(grouping: records, by: \.caseKey)
        return grouped.values.compactMap(TestCaseSummary.init(attempts:)).sorted { lhs, rhs in
            if lhs.modulePath != rhs.modulePath { return lhs.modulePath < rhs.modulePath }
            if lhs.taskPath != rhs.taskPath { return lhs.taskPath < rhs.taskPath }
            if lhs.suiteName != rhs.suiteName { return lhs.suiteName < rhs.suiteName }
            if lhs.className != rhs.className { return lhs.className < rhs.className }
            if lhs.testName != rhs.testName { return lhs.testName < rhs.testName }
            return lhs.id < rhs.id
        }
    }
}

public struct TestExplorerFilter: Hashable, Sendable {
    public var module: String?
    public var suite: String?
    public var outcome: TestExplorerOutcomeFilter
    public var searchText: String
    public var sortOrder: TestExplorerSortOrder

    public init(
        module: String? = nil,
        suite: String? = nil,
        outcome: TestExplorerOutcomeFilter = .all,
        searchText: String = "",
        sortOrder: TestExplorerSortOrder = .durationDescending
    ) {
        self.module = module
        self.suite = suite
        self.outcome = outcome
        self.searchText = searchText
        self.sortOrder = sortOrder
    }
}

public struct TestExplorerState: Hashable, Sendable {
    public let cases: [TestCaseSummary]
    public let modules: [String]
    public let suites: [String]
    public let failedCount: Int
    public let passedOnRetryCount: Int
    public let ambiguousRepeatCount: Int
    public let passedCount: Int
    public let skippedCount: Int
    public let unknownCount: Int
    public let totalAttempts: Int
    public let coverageState: EvidenceState?

    public init(attempts: [TestAttemptRecord], coverageState: EvidenceState? = nil) {
        self.init(cases: TestCaseSummary.summarize(attempts), coverageState: coverageState)
    }

    public init(cases: [TestCaseSummary], coverageState: EvidenceState? = nil) {
        self.cases = cases
        self.modules = Set(cases.map(\.modulePath)).sorted()
        self.suites = Set(cases.map(\.suiteName)).sorted()
        var failed = 0
        var retried = 0
        var ambiguous = 0
        var passed = 0
        var skipped = 0
        var unknown = 0
        var attempts = 0
        for testCase in cases {
            attempts += testCase.attempts.count
            if testCase.hasAmbiguousRepeat {
                ambiguous += 1
            }
            if testCase.finalOutcome == .failed {
                failed += 1
            } else if testCase.passedOnRetry {
                retried += 1
            } else if testCase.finalOutcome == .passed {
                passed += 1
            } else if testCase.finalOutcome == .skipped {
                skipped += 1
            } else {
                unknown += 1
            }
        }
        self.failedCount = failed
        self.passedOnRetryCount = retried
        self.ambiguousRepeatCount = ambiguous
        self.passedCount = passed
        self.skippedCount = skipped
        self.unknownCount = unknown
        self.totalAttempts = attempts
        self.coverageState = coverageState
    }

    public var hasIncompleteCoverage: Bool {
        coverageState == .partial || coverageState == .missing || unknownCount > 0
    }

    public static func initialFilter(for cases: [TestCaseSummary]) -> TestExplorerFilter {
        if cases.contains(where: { $0.finalOutcome == .failed }) {
            return TestExplorerFilter(
                outcome: .failed,
                sortOrder: .failuresFirstThenDuration
            )
        }
        return TestExplorerFilter(
            outcome: .all,
            sortOrder: .durationDescending
        )
    }

    public var initialFilter: TestExplorerFilter {
        Self.initialFilter(for: cases)
    }

    public func count(for filter: TestExplorerOutcomeFilter) -> Int {
        switch filter {
        case .all: cases.count
        case .failed: failedCount
        case .passedOnRetry: passedOnRetryCount
        case .passed: passedCount
        case .skipped: skippedCount
        }
    }

    public func suites(in module: String?) -> [String] {
        guard let module else { return suites }
        return Set(cases.filter { $0.modulePath == module }.map(\.suiteName)).sorted()
    }

    public func filteredCases(using filter: TestExplorerFilter) -> [TestCaseSummary] {
        let query = filter.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = cases.filter { testCase in
            if let module = filter.module, testCase.modulePath != module {
                return false
            }
            if let suite = filter.suite, testCase.suiteName != suite {
                return false
            }
            if !testCase.matches(outcome: filter.outcome) {
                return false
            }
            if !query.isEmpty {
                let fields = [
                    testCase.testName,
                    testCase.className,
                    testCase.suiteName,
                    testCase.modulePath,
                    testCase.taskPath,
                    testCase.caseKey
                ]
                if !fields.contains(where: { $0.localizedCaseInsensitiveContains(query) }) {
                    return false
                }
            }
            return true
        }

        return matches.sorted { lhs, rhs in
            switch filter.sortOrder {
            case .failuresFirstThenDuration:
                let leftRank = outcomeRank(lhs)
                let rightRank = outcomeRank(rhs)
                if leftRank != rightRank { return leftRank < rightRank }
                if lhs.totalDuration != rhs.totalDuration { return lhs.totalDuration > rhs.totalDuration }
                return stableOrder(lhs, rhs)
            case .durationDescending:
                if lhs.totalDuration != rhs.totalDuration { return lhs.totalDuration > rhs.totalDuration }
                return stableOrder(lhs, rhs)
            case .durationAscending:
                if lhs.totalDuration != rhs.totalDuration { return lhs.totalDuration < rhs.totalDuration }
                return stableOrder(lhs, rhs)
            case .nameAscending:
                if lhs.className != rhs.className { return lhs.className < rhs.className }
                if lhs.testName != rhs.testName { return lhs.testName < rhs.testName }
                if lhs.modulePath != rhs.modulePath { return lhs.modulePath < rhs.modulePath }
                if lhs.taskPath != rhs.taskPath { return lhs.taskPath < rhs.taskPath }
                return lhs.id < rhs.id
            }
        }
    }

    private func outcomeRank(_ testCase: TestCaseSummary) -> Int {
        if testCase.finalOutcome == .failed { return 0 }
        if testCase.passedOnRetry { return 1 }
        if testCase.finalOutcome == .passed { return 2 }
        if testCase.finalOutcome == .skipped { return 3 }
        return 4
    }

    private func stableOrder(_ lhs: TestCaseSummary, _ rhs: TestCaseSummary) -> Bool {
        if lhs.modulePath != rhs.modulePath { return lhs.modulePath < rhs.modulePath }
        if lhs.className != rhs.className { return lhs.className < rhs.className }
        if lhs.testName != rhs.testName { return lhs.testName < rhs.testName }
        return lhs.id < rhs.id
    }
}
