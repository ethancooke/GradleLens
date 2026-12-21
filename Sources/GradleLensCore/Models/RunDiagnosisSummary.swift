import Foundation

public struct RunDiagnosisSummary: Hashable, Sendable {
    public enum Severity: String, Hashable, Sendable {
        case failure
        case regression
        case improvement
        case steady
        case missingEvidence
    }

    public enum NextCheckAction: Hashable, Sendable {
        case comparePrevious
        case compareTypical
        case inspectFailedTests
        case inspectFailedTask(String)
        case inspectLogOrJUnit
        case openCaptureRun
        case showTrends
    }

    public let severity: Severity
    public let headline: String
    public let magnitudeOrFailure: String
    public let evidenceLimits: [String]
    public let nextCheckTitle: String
    public let nextCheckDetail: String
    public let nextCheckAction: NextCheckAction

    public init(
        severity: Severity,
        headline: String,
        magnitudeOrFailure: String,
        evidenceLimits: [String],
        nextCheckTitle: String,
        nextCheckDetail: String,
        nextCheckAction: NextCheckAction
    ) {
        self.severity = severity
        self.headline = headline
        self.magnitudeOrFailure = magnitudeOrFailure
        self.evidenceLimits = evidenceLimits
        self.nextCheckTitle = nextCheckTitle
        self.nextCheckDetail = nextCheckDetail
        self.nextCheckAction = nextCheckAction
    }

    public static func build(
        detail: BuildDetail,
        comparison: BuildComparison?,
        insight: BuildInsights? = nil
    ) -> RunDiagnosisSummary {
        let record = detail.record
        let insight = insight?.run.id == record.id ? insight : nil
        let comparison = comparison?.candidate.id == record.id ? comparison : nil
        let context = record.context
        let coverage = context.effectiveCoverage
        let report = detail.report
        let testState = report?.testExecutions.flatMap {
            $0.isEmpty ? nil : TestExplorerState(attempts: $0, coverageState: coverage.tests)
        }
        let limits = collectEvidenceLimits(
            record: record,
            report: report,
            comparison: insight?.slow == true ? nil : comparison,
            insight: insight,
            testState: testState
        )

        if record.outcome == .failed {
            if let testState, testState.failedCount > 0 {
                return failedTestsSummary(testState: testState, limits: limits)
            }
            return failedRunSummary(record: record, report: report, limits: limits)
        }

        let missingTasks = report == nil
            || (coverage.tasks == .missing && report?.tasks.isEmpty != false)
            || (report?.tasks.isEmpty == true && !context.flags.contains("dry run") && coverage.tasks != .empty)

        if context.partial
            || record.outcome == .unknown
            || context.basis == .unavailable
            || context.basis == .legacy
            || missingTasks
        {
            return missingEvidenceSummary(record: record, report: report, limits: limits)
        }

        if let insight, insight.slow, let median = insight.median {
            return regressionFromInsight(
                record: record,
                median: median,
                insight: insight,
                limits: limits
            )
        }

        if let comparison, comparison.canCompareDuration {
            let delta = comparison.durationDelta
            let baseDuration = comparison.baseline.duration
            let threshold = max(0.5, baseDuration * 0.2)
            let topCause = previousChangeLabel(comparison, slower: delta >= 0)

            if delta.isFinite, baseDuration.isFinite, delta >= threshold {
                return RunDiagnosisSummary(
                    severity: .regression,
                    headline: "\(DurationFormat.display(delta)) slower than previous match\(topCause.map { " — \($0)" } ?? "")",
                    magnitudeOrFailure: formatDelta(delta, against: baseDuration, referenceLabel: "previous match"),
                    evidenceLimits: limits,
                    nextCheckTitle: "Compare with previous match",
                    nextCheckDetail: "Confirms which tasks lost reuse, ran serially, or grew slower.",
                    nextCheckAction: .comparePrevious
                )
            }

            if delta.isFinite, baseDuration.isFinite, delta <= -threshold {
                return RunDiagnosisSummary(
                    severity: .improvement,
                    headline: "\(DurationFormat.display(abs(delta))) faster than previous match\(topCause.map { " — \($0)" } ?? "")",
                    magnitudeOrFailure: formatDelta(delta, against: baseDuration, referenceLabel: "previous match"),
                    evidenceLimits: limits,
                    nextCheckTitle: "Compare with previous match",
                    nextCheckDetail: "Confirms which tasks were reused or finished sooner.",
                    nextCheckAction: .comparePrevious
                )
            }

            let hasReuseLoss = comparison.cacheFlips.contains { $0.reuseExplanation?.isReuseLoss == true }
            return RunDiagnosisSummary(
                severity: .steady,
                headline: hasReuseLoss ? "Steady total time, though reuse changed" : "Steady compared with previous match",
                magnitudeOrFailure: formatDelta(delta, against: baseDuration, referenceLabel: "previous match"),
                evidenceLimits: limits,
                nextCheckTitle: hasReuseLoss ? "Compare with previous match" : "View command trends",
                nextCheckDetail: hasReuseLoss
                    ? "Checks which tasks switched from cached or up-to-date to executed."
                    : "Tracks whether duration and reuse stay consistent across runs.",
                nextCheckAction: hasReuseLoss ? .comparePrevious : .showTrends
            )
        }

        if let insight, let median = insight.median {
            let delta = record.duration - median
            return RunDiagnosisSummary(
                severity: .steady,
                headline: "No slowdown detected",
                magnitudeOrFailure: "\(record.durationLabel) vs \(DurationFormat.display(median)) median (\(insight.baseline.count) matches · \(DurationFormat.signed(delta)))",
                evidenceLimits: limits,
                nextCheckTitle: "View command trends",
                nextCheckDetail: "Tracks duration, reuse, and failures across recent runs for this command.",
                nextCheckAction: .showTrends
            )
        }

        let needsClientCapture = context.reportSource == .automatic
        return RunDiagnosisSummary(
            severity: .steady,
            headline: "Baseline run recorded",
            magnitudeOrFailure: "\(record.durationLabel) · \(context.basis.rawValue) · no earlier matching run yet",
            evidenceLimits: limits,
            nextCheckTitle: needsClientCapture ? "Capture a run with client timing" : "View command trends",
            nextCheckDetail: needsClientCapture
                ? "Adds client startup, configuration, and exit bounds for future comparisons."
                : "Monitors subsequent runs for this command once more matches exist.",
            nextCheckAction: needsClientCapture ? .openCaptureRun : .showTrends
        )
    }

    private static func failedTestsSummary(
        testState: TestExplorerState,
        limits: [String]
    ) -> RunDiagnosisSummary {
        let failedCases = testState.cases.filter { $0.finalOutcome == .failed }
        let distinctTasks = Set(failedCases.map(\.taskPath)).sorted()
        let distinctSuites = Set(failedCases.map(\.suiteName)).sorted()
        let first = failedCases[0]

        let headline: String
        if testState.failedCount == 1 {
            headline = "1 test failed in \(first.taskPath)"
        } else if distinctTasks.count == 1 {
            headline = "\(testState.failedCount) tests failed in \(distinctTasks[0])"
        } else {
            headline = "\(testState.failedCount) tests failed across \(distinctTasks.count) tasks"
        }

        let ambiguousNote = testState.ambiguousRepeatCount > 0
            ? " · \(testState.ambiguousRepeatCount) ambiguous repeat\(testState.ambiguousRepeatCount == 1 ? "" : "s")"
            : ""
        let magnitudeOrFailure: String
        if failedCases.count == 1 {
            let repeatFlag = first.hasAmbiguousRepeat ? " (ambiguous repeat — failure kept visible)" : ""
            magnitudeOrFailure = "\(first.suiteName) · \(first.displayName)\(repeatFlag)"
        } else if failedCases.count == 2 {
            magnitudeOrFailure = "\(failedCases[0].suiteName).\(failedCases[0].testName) and \(failedCases[1].suiteName).\(failedCases[1].testName)\(ambiguousNote)"
        } else {
            let suiteLabel = distinctSuites.count == 1 ? "suite" : "suites"
            magnitudeOrFailure = "\(first.suiteName).\(first.testName) and \(testState.failedCount - 1) more across \(distinctSuites.count) \(suiteLabel)\(ambiguousNote)"
        }

        return RunDiagnosisSummary(
            severity: .failure,
            headline: headline,
            magnitudeOrFailure: magnitudeOrFailure,
            evidenceLimits: limits,
            nextCheckTitle: "Inspect failed tests",
            nextCheckDetail: "Opens the test explorer filtered to failing cases with distinct suites and attempts preserved.",
            nextCheckAction: .inspectFailedTests
        )
    }

    private static func failedRunSummary(
        record: BuildRecord,
        report: ProfileReport?,
        limits: [String]
    ) -> RunDiagnosisSummary {
        let context = record.context
        let contextFailedTasks = context.failedTasks.filter { !$0.isEmpty }
        let reportFailedTasks = (report?.tasks ?? []).filter { $0.result == .failed }.map(\.path)
        let failedTasks = contextFailedTasks.isEmpty ? reportFailedTasks : contextFailedTasks

        if let firstTask = failedTasks.first {
            let headline = failedTasks.count == 1
                ? "Task \(firstTask) failed"
                : "\(failedTasks.count) tasks failed, starting with \(firstTask)"
            let taskDetail: String
            if failedTasks.count == 1 {
                taskDetail = "Failed task: \(firstTask)"
            } else {
                let extra = failedTasks.count > 3 ? " and \(failedTasks.count - 3) more" : ""
                taskDetail = failedTasks.prefix(3).joined(separator: ", ") + extra
            }
            let failurePrefix = context.failure.map { "\($0) · " } ?? ""
            return RunDiagnosisSummary(
                severity: .failure,
                headline: headline,
                magnitudeOrFailure: failurePrefix + taskDetail,
                evidenceLimits: limits,
                nextCheckTitle: "Inspect \(firstTask)",
                nextCheckDetail: "Filters the task list to the failing task and opens its details.",
                nextCheckAction: .inspectFailedTask(firstTask)
            )
        }

        let headline: String
        if context.scriptFailed == true {
            headline = "Build script failed"
        } else if context.failure == "TaskSelectionException" {
            headline = "Gradle could not select a task"
        } else if context.workOutcome == .succeeded {
            headline = "Client failed after Gradle work completed"
        } else {
            headline = "Build failed without a recorded failing task"
        }

        var parts: [String] = []
        if let failure = context.failure, !failure.isEmpty {
            parts.append(failure)
        }
        if let exitCode = context.exitCode {
            parts.append("exit code \(exitCode)")
        }
        let detail = parts.isEmpty
            ? "Raw logs and exception text are omitted from GradleLens."
            : parts.joined(separator: " · ")

        return RunDiagnosisSummary(
            severity: .failure,
            headline: headline,
            magnitudeOrFailure: detail,
            evidenceLimits: limits,
            nextCheckTitle: "Inspect log or JUnit XML…",
            nextCheckDetail: "Reads one local log or XML file to check the failure output without saving it.",
            nextCheckAction: .inspectLogOrJUnit
        )
    }

    private static func missingEvidenceSummary(
        record: BuildRecord,
        report: ProfileReport?,
        limits: [String]
    ) -> RunDiagnosisSummary {
        let context = record.context
        let headline: String
        if context.partial {
            headline = "Incomplete or conflicting capture evidence"
        } else if record.outcome == .unknown {
            headline = "Run outcome could not be confirmed"
        } else if context.basis == .unavailable {
            headline = "Elapsed timing is unavailable for this run"
        } else if context.basis == .legacy {
            headline = "Legacy capture limits baseline accuracy"
        } else if report == nil {
            headline = "Missing task evidence for this run"
        } else {
            headline = "Missing task execution evidence"
        }

        let magnitudeOrFailure: String
        if context.basis == .unavailable {
            magnitudeOrFailure = "Duration unavailable · outcome \(record.outcome.displayName.lowercased())"
        } else if report == nil {
            magnitudeOrFailure = "\(record.durationLabel) recorded · summary metadata only (no task or phase report)"
        } else if context.partial {
            magnitudeOrFailure = "\(record.durationLabel) · \(context.basis.rawValue) · automatic comparisons disabled"
        } else if context.basis == .legacy {
            magnitudeOrFailure = "\(record.durationLabel) · \(context.basis.rawValue) · excluded from performance baselines"
        } else {
            magnitudeOrFailure = "\(record.durationLabel) · \(context.basis.rawValue) · outcome \(record.outcome.displayName.lowercased())"
        }

        if context.reportSource?.isCurrentCapture != true {
            return RunDiagnosisSummary(
                severity: .missingEvidence,
                headline: headline,
                magnitudeOrFailure: magnitudeOrFailure,
                evidenceLimits: limits,
                nextCheckTitle: "Capture a run with full evidence",
                nextCheckDetail: "Sets up local task capture so future runs record outcomes, timing, and tasks.",
                nextCheckAction: .openCaptureRun
            )
        }

        return RunDiagnosisSummary(
            severity: .missingEvidence,
            headline: headline,
            magnitudeOrFailure: magnitudeOrFailure,
            evidenceLimits: limits,
            nextCheckTitle: "Inspect log or JUnit XML…",
            nextCheckDetail: "Checks one local log or XML file to confirm details missing from the capture.",
            nextCheckAction: .inspectLogOrJUnit
        )
    }

    private static func regressionFromInsight(
        record: BuildRecord,
        median: Double,
        insight: BuildInsights,
        limits: [String]
    ) -> RunDiagnosisSummary {
        let delta = record.duration - median
        let topCause = typicalChangeLabel(insight)
        let headline: String
        if insight.sustained {
            let suffix = topCause.map { " — \($0)" } ?? ""
            headline = "3 consecutive slow matches — latest \(DurationFormat.display(delta)) slower\(suffix)"
        } else {
            let suffix = topCause.map { " — \($0)" } ?? ""
            headline = "\(DurationFormat.display(delta)) slower than typical baseline\(suffix)"
        }
        let magnitude = formatDelta(
            delta,
            against: median,
            referenceLabel: "\(DurationFormat.display(median)) median (\(insight.baseline.count) matches)"
        )
        let canCompare = insight.representative != nil
        return RunDiagnosisSummary(
            severity: .regression,
            headline: headline,
            magnitudeOrFailure: magnitude,
            evidenceLimits: limits,
            nextCheckTitle: canCompare ? "Compare with typical run" : "View command trends",
            nextCheckDetail: canCompare
                ? "Opens the matching run closest to the baseline median."
                : "Shows whether this slowdown is a single spike or a sustained shift.",
            nextCheckAction: canCompare ? .compareTypical : .showTrends
        )
    }

    private static func collectEvidenceLimits(
        record: BuildRecord,
        report: ProfileReport?,
        comparison: BuildComparison?,
        insight: BuildInsights?,
        testState: TestExplorerState?
    ) -> [String] {
        let context = record.context
        let coverage = context.effectiveCoverage
        var limits: [String] = []

        if context.partial {
            limits.append("Incomplete or conflicting evidence. Automatic comparisons are disabled.")
        }
        if context.basis == .legacy {
            limits.append("Legacy capture can include stale timing and is excluded from performance baselines.")
        }
        if context.basis == .unavailable {
            limits.append("No reliable elapsed duration was recorded for this run.")
        }
        if record.outcome == .unknown {
            limits.append("No reliable final result was recorded. A blank profile result cannot establish success.")
        }
        if context.reportSource == .automatic || context.basis == .span {
            limits.append("Automatic task-only timing omits client startup, configuration, and exit time.")
        }
        if report == nil {
            limits.append("Only summary metadata remains. Task, test, and phase evidence are unavailable.")
        } else if report?.tasks.isEmpty == true {
            limits.append("No task execution entries were recorded for this run.")
        }

        if let testState {
            if testState.ambiguousRepeatCount > 0 {
                let noun = testState.ambiguousRepeatCount == 1 ? "case has" : "cases have"
                limits.append("\(testState.ambiguousRepeatCount) test \(noun) ambiguous repeated attempts without confirmed retry evidence.")
            }
            if testState.hasIncompleteCoverage {
                limits.append("Test event coverage is partial or includes unknown outcomes.")
            }
        } else if coverage.tests == .missing || coverage.tests == .disabled {
            limits.append("Live test events were not recorded for this run.")
        }

        if coverage.configuration == .missing || coverage.configuration == .disabled {
            limits.append("Configuration phase timing was not recorded.")
        }
        if coverage.dependencies == .missing || coverage.dependencies == .disabled {
            limits.append("Dependency graph data was not recorded.")
        }
        if coverage.trace == .disabled {
            limits.append("Input and script tracing was disabled for this run.")
        } else if coverage.trace == .partial {
            limits.append("Input and script tracing was incomplete.")
        }

        if let insight, !insight.changedSettings.isEmpty {
            limits.append("Recorded settings differ from the preceding success (\(insight.changedSettings.joined(separator: ", "))).")
        }
        if let comparison, comparison.canCompareDuration, !comparison.hasTaskEvidence {
            limits.append("Task-level evidence is unavailable for comparison against the previous match.")
        } else if comparison == nil && insight?.median == nil && record.eligible {
            if let count = insight?.baseline.count, count > 0 {
                let noun = count == 1 ? "run" : "runs"
                limits.append("Only \(count) earlier matching \(noun); five are needed to flag a slowdown.")
            } else {
                limits.append("No earlier matching baseline run is available yet.")
            }
        }

        return limits
    }

    private static func previousChangeLabel(_ comparison: BuildComparison, slower: Bool) -> String? {
        if let parts = comparison.elapsedChange?.parts {
            let candidate = parts
                .filter { $0.kind != .other && (slower ? $0.delta > 0 : $0.delta < 0) }
                .max { abs($0.delta) < abs($1.delta) }
            if let part = candidate {
                switch part.kind {
                case .reran:
                    return part.paths.count == 1
                        ? "1 task reran instead of reusing outputs"
                        : "tasks lost output reuse"
                case .overlap:
                    return part.delta > 0 ? "tasks ran with less overlap" : "tasks ran with more overlap"
                case .gaps:
                    return part.delta > 0 ? "longer gaps between tasks" : "shorter gaps between tasks"
                case .before:
                    return part.delta > 0 ? "longer before first task" : "faster startup before tasks"
                case .after:
                    return part.delta > 0 ? "longer after last task" : "faster shutdown after tasks"
                case .task:
                    return part.delta > 0 ? "\(part.title) slowed down" : "\(part.title) sped up"
                case .other:
                    break
                }
            }
        }

        if slower {
            let losses = comparison.cacheFlips.filter { $0.reuseExplanation?.isReuseLoss == true }
            if losses.count == 1 {
                return "\(losses[0].path) lost reuse"
            }
            if losses.count > 1 {
                return "\(losses.count) tasks lost reuse"
            }
        }

        return nil
    }

    private static func typicalChangeLabel(_ insight: BuildInsights) -> String? {
        if let finding = insight.findings.first(where: { $0.kind != .hotspot }) {
            switch finding.kind {
            case .reuse:
                return "task reuse fell"
            case .reran:
                return finding.task.map { "\($0) reran" } ?? "task reran instead of reusing outputs"
            case .overlap:
                return "tasks ran with less overlap"
            case .slowerTask:
                return finding.task.map { "\($0) slowed down" } ?? "slower task execution"
            case .newTask:
                return finding.task.map { "new task \($0)" } ?? "new task appeared"
            case .before:
                return "longer before first task"
            case .after:
                return "longer after last task"
            case .gaps:
                return "longer gaps between tasks"
            case .hotspot:
                return nil
            }
        }

        return nil
    }

    private static func formatDelta(
        _ delta: TimeInterval,
        against reference: TimeInterval,
        referenceLabel: String
    ) -> String {
        let signed = DurationFormat.signed(delta)
        let percentText: String
        if reference.isFinite, reference > 0, delta.isFinite {
            let percent = Int(((delta / reference) * 100).rounded())
            percentText = " (\(percent > 0 ? "+" : "")\(percent)%)"
        } else {
            percentText = ""
        }
        return "\(signed)\(percentText) vs \(referenceLabel)"
    }
}
