import Foundation

public struct TestAttemptLink: Identifiable, Hashable, Sendable {
    public let id: String
    public let runID: UUID
    public let startedAt: Date
    public let taskPath: String
    public let attempt: Int
    public let outcome: TestAttemptOutcome
    public let duration: TimeInterval
    public let failureCount: Int

    public init(
        runID: UUID,
        startedAt: Date,
        taskPath: String,
        attempt: Int,
        outcome: TestAttemptOutcome,
        duration: TimeInterval,
        failureCount: Int
    ) {
        self.id = "\(runID.uuidString)#\(taskPath)#\(attempt)"
        self.runID = runID
        self.startedAt = startedAt
        self.taskPath = taskPath
        self.attempt = max(1, attempt)
        self.outcome = outcome
        self.duration = max(0, duration.isFinite ? duration : 0)
        self.failureCount = max(0, failureCount)
    }
}

public enum TestRunClassification: String, Hashable, Codable, Sendable, CaseIterable {
    case passedClean
    case passedOnRetry
    case failed
    case skipped
    case unknown

    public var displayName: String {
        switch self {
        case .passedClean: "Passed"
        case .passedOnRetry: "Passed on retry"
        case .failed: "Failed"
        case .skipped: "Skipped"
        case .unknown: "Unknown"
        }
    }

    public static func classify(_ summary: TestCaseSummary) -> TestRunClassification {
        if summary.finalOutcome == .failed {
            return .failed
        }
        if summary.passedOnRetry {
            return .passedOnRetry
        }
        switch summary.finalOutcome {
        case .passed:
            return .passedClean
        case .skipped:
            return .skipped
        case .failed:
            return .failed
        case .unknown:
            return .unknown
        }
    }
}

public enum TestInstabilityKind: String, Hashable, Codable, Sendable, CaseIterable {
    case consistentPass
    case consistentFail
    case withinRunRetry
    case inconsistentAcrossRuns
    case bothWithinRunRetryAndAcrossRuns
    case skippedOnly
    case insufficientData

    public var displayName: String {
        switch self {
        case .consistentPass: "Consistent pass"
        case .consistentFail: "Consistent fail"
        case .withinRunRetry: "Passed on retry (within run)"
        case .inconsistentAcrossRuns: "Inconsistent across runs"
        case .bothWithinRunRetryAndAcrossRuns: "Retry and across-run flips"
        case .skippedOnly: "Skipped only"
        case .insufficientData: "Insufficient data"
        }
    }

    public var explanation: String {
        switch self {
        case .consistentPass:
            "Every observed run passed without retries."
        case .consistentFail:
            "Every observed run ended in failure."
        case .withinRunRetry:
            "At least one run failed an earlier attempt and passed on retry within the same run. Final outcomes across runs did not flip between pass and fail."
        case .inconsistentAcrossRuns:
            "Different runs produced conflicting final outcomes without within-run retries."
        case .bothWithinRunRetryAndAcrossRuns:
            "Observed both within-run retries (failed then passed in the same run) and conflicting final outcomes across different runs."
        case .skippedOnly:
            "Every observed run skipped this test."
        case .insufficientData:
            "Observed runs did not provide a clear pass or fail pattern."
        }
    }

    public static func classify(
        passedCleanCount: Int,
        withinRunRetryCount: Int,
        failedRunCount: Int,
        skippedRunCount: Int,
        unknownRunCount: Int
    ) -> TestInstabilityKind {
        let hasWithinRunRetry = withinRunRetryCount > 0
        let hasFinalPass = passedCleanCount > 0 || withinRunRetryCount > 0
        let hasFinalFail = failedRunCount > 0
        let hasAcrossRunFlip = hasFinalPass && hasFinalFail

        if hasWithinRunRetry && hasAcrossRunFlip {
            return .bothWithinRunRetryAndAcrossRuns
        }
        if hasAcrossRunFlip {
            return .inconsistentAcrossRuns
        }
        if hasWithinRunRetry {
            return .withinRunRetry
        }
        if passedCleanCount > 0 && failedRunCount == 0 && skippedRunCount == 0 && unknownRunCount == 0 {
            return .consistentPass
        }
        if failedRunCount > 0 && passedCleanCount == 0 && skippedRunCount == 0 && unknownRunCount == 0 {
            return .consistentFail
        }
        if skippedRunCount > 0 && passedCleanCount == 0 && failedRunCount == 0 && unknownRunCount == 0 {
            return .skippedOnly
        }
        return .insufficientData
    }
}

public struct TestCaseHistory: Identifiable, Hashable, Sendable {
    public let id: String
    public let taskPath: String
    public let modulePath: String
    public let suiteName: String
    public let className: String
    public let testName: String
    public let runCount: Int
    public let totalAttemptCount: Int
    public let failedRunCount: Int
    public let withinRunRetryCount: Int
    public let passedCleanCount: Int
    public let skippedRunCount: Int
    public let durationPercentiles: TrendPercentiles?
    public let instability: TestInstabilityKind
    public let attemptLinks: [TestAttemptLink]
    public let latestFailureRunID: UUID?
    public let lastCleanPassRunID: UUID?

    public init(
        id: String,
        taskPath: String,
        modulePath: String,
        suiteName: String,
        className: String,
        testName: String,
        runCount: Int,
        totalAttemptCount: Int,
        failedRunCount: Int,
        withinRunRetryCount: Int,
        passedCleanCount: Int,
        skippedRunCount: Int,
        durationPercentiles: TrendPercentiles?,
        instability: TestInstabilityKind,
        attemptLinks: [TestAttemptLink],
        latestFailureRunID: UUID?,
        lastCleanPassRunID: UUID?
    ) {
        self.id = id
        self.taskPath = taskPath
        self.modulePath = modulePath
        self.suiteName = suiteName
        self.className = className
        self.testName = testName
        self.runCount = runCount
        self.totalAttemptCount = totalAttemptCount
        self.failedRunCount = failedRunCount
        self.withinRunRetryCount = withinRunRetryCount
        self.passedCleanCount = passedCleanCount
        self.skippedRunCount = skippedRunCount
        self.durationPercentiles = durationPercentiles
        self.instability = instability
        self.attemptLinks = attemptLinks
        self.latestFailureRunID = latestFailureRunID
        self.lastCleanPassRunID = lastCleanPassRunID
    }

    public var caseKey: String { id }
    public var displayName: String { "\(className).\(testName)" }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(taskPath)
        hasher.combine(modulePath)
        hasher.combine(suiteName)
        hasher.combine(className)
        hasher.combine(testName)
        hasher.combine(runCount)
        hasher.combine(totalAttemptCount)
        hasher.combine(failedRunCount)
        hasher.combine(withinRunRetryCount)
        hasher.combine(passedCleanCount)
        hasher.combine(skippedRunCount)
        if let percentiles = durationPercentiles {
            hasher.combine(true)
            hasher.combine(percentiles.count)
            hasher.combine(percentiles.p50)
            hasher.combine(percentiles.p90)
            hasher.combine(percentiles.p99)
        } else {
            hasher.combine(false)
        }
        hasher.combine(instability)
        hasher.combine(attemptLinks)
        hasher.combine(latestFailureRunID)
        hasher.combine(lastCleanPassRunID)
    }
}

public enum TestHistoryAnalyzer {
    private struct RunObservation {
        let runID: UUID
        let startedAt: Date
        let summary: TestCaseSummary
    }

    public static func analyze(details: [BuildDetail]) -> [TestCaseHistory] {
        let grouped = collectObservations(from: details, caseKeyFilter: nil)
        return grouped.values.compactMap(buildHistory(from:)).sorted { lhs, rhs in
            if lhs.failedRunCount != rhs.failedRunCount {
                return lhs.failedRunCount > rhs.failedRunCount
            }
            if lhs.withinRunRetryCount != rhs.withinRunRetryCount {
                return lhs.withinRunRetryCount > rhs.withinRunRetryCount
            }
            let lhsP90 = lhs.durationPercentiles?.p90 ?? -1
            let rhsP90 = rhs.durationPercentiles?.p90 ?? -1
            if lhsP90 != rhsP90 {
                return lhsP90 > rhsP90
            }
            if lhs.modulePath != rhs.modulePath { return lhs.modulePath < rhs.modulePath }
            if lhs.className != rhs.className { return lhs.className < rhs.className }
            if lhs.testName != rhs.testName { return lhs.testName < rhs.testName }
            return lhs.id < rhs.id
        }
    }

    public static func history(for caseKey: String, in details: [BuildDetail]) -> TestCaseHistory? {
        let grouped = collectObservations(from: details, caseKeyFilter: caseKey)
        guard let observations = grouped[caseKey] else { return nil }
        return buildHistory(from: observations)
    }

    private static func collectObservations(
        from details: [BuildDetail],
        caseKeyFilter: String?
    ) -> [String: [RunObservation]] {
        let ordered = details.sorted { lhs, rhs in
            if lhs.record.startedAt != rhs.record.startedAt {
                return lhs.record.startedAt > rhs.record.startedAt
            }
            return lhs.record.id.uuidString > rhs.record.id.uuidString
        }

        var seenRuns = Set<UUID>()
        var grouped: [String: [RunObservation]] = [:]

        for detail in ordered {
            // Missing, up-to-date, or cache-restored runs/tasks must never be counted
            // as executed test passes, failures, or skips.
            guard let report = detail.report, let executions = report.testExecutions, !executions.isEmpty else {
                continue
            }
            guard seenRuns.insert(detail.record.id).inserted else {
                continue
            }
            let nonExecutedTaskPaths = Set(
                report.tasks
                    .filter { $0.result == .fromCache || $0.result == .upToDate }
                    .map(\.path)
            )
            let relevant = executions.filter { execution in
                guard !nonExecutedTaskPaths.contains(execution.taskPath) else { return false }
                if let caseKeyFilter {
                    return execution.caseKey == caseKeyFilter
                }
                return true
            }
            guard !relevant.isEmpty else { continue }

            for summary in TestCaseSummary.summarize(relevant) {
                grouped[summary.caseKey, default: []].append(
                    RunObservation(
                        runID: detail.record.id,
                        startedAt: detail.record.startedAt,
                        summary: summary
                    )
                )
            }
        }

        return grouped
    }

    private static func buildHistory(from observations: [RunObservation]) -> TestCaseHistory? {
        guard let newest = observations.first else { return nil }

        var totalAttempts = 0
        var failedRuns = 0
        var withinRunRetries = 0
        var passedClean = 0
        var skippedRuns = 0
        var unknownRuns = 0
        var latestFailureRunID: UUID?
        var lastCleanPassRunID: UUID?
        var runDurations: [Double] = []
        var links: [TestAttemptLink] = []

        runDurations.reserveCapacity(observations.count)

        for obs in observations {
            let summary = obs.summary
            totalAttempts += summary.attempts.count
            runDurations.append(summary.totalDuration)

            let classification = TestRunClassification.classify(summary)
            switch classification {
            case .passedClean:
                passedClean += 1
                if lastCleanPassRunID == nil {
                    lastCleanPassRunID = obs.runID
                }
            case .passedOnRetry:
                withinRunRetries += 1
            case .failed:
                failedRuns += 1
                if latestFailureRunID == nil {
                    latestFailureRunID = obs.runID
                }
            case .skipped:
                skippedRuns += 1
            case .unknown:
                unknownRuns += 1
            }

            // Emit attempts newest-first within each run so the final outcome leads.
            for attempt in summary.attempts.reversed() {
                links.append(
                    TestAttemptLink(
                        runID: obs.runID,
                        startedAt: obs.startedAt,
                        taskPath: attempt.taskPath,
                        attempt: attempt.attempt,
                        outcome: attempt.outcome,
                        duration: attempt.duration,
                        failureCount: attempt.failureCount
                    )
                )
            }
        }

        let instability = TestInstabilityKind.classify(
            passedCleanCount: passedClean,
            withinRunRetryCount: withinRunRetries,
            failedRunCount: failedRuns,
            skippedRunCount: skippedRuns,
            unknownRunCount: unknownRuns
        )

        return TestCaseHistory(
            id: newest.summary.caseKey,
            taskPath: newest.summary.taskPath,
            modulePath: newest.summary.modulePath,
            suiteName: newest.summary.suiteName,
            className: newest.summary.className,
            testName: newest.summary.testName,
            runCount: observations.count,
            totalAttemptCount: totalAttempts,
            failedRunCount: failedRuns,
            withinRunRetryCount: withinRunRetries,
            passedCleanCount: passedClean,
            skippedRunCount: skippedRuns,
            durationPercentiles: TrendPercentiles(runDurations),
            instability: instability,
            attemptLinks: links,
            latestFailureRunID: latestFailureRunID,
            lastCleanPassRunID: lastCleanPassRunID
        )
    }
}
