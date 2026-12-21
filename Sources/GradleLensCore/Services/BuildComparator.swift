import Foundation

public struct PhaseDelta: Sendable, Hashable, Identifiable {
    public var id: String { name }
    public let name: String
    public let baseline: TimeInterval
    public let candidate: TimeInterval

    public init(name: String, baseline: TimeInterval, candidate: TimeInterval) {
        self.name = name
        self.baseline = baseline
        self.candidate = candidate
    }

    public var delta: TimeInterval { candidate - baseline }
}

public struct ReuseExplanation: Sendable, Hashable {
    public let previousOutcome: TaskResult
    public let currentOutcome: TaskResult
    public let reasons: [String]
    public let changedInputs: [String]
    public let baselineReasons: [String]

    public init(
        previousOutcome: TaskResult,
        currentOutcome: TaskResult,
        reasons: [String],
        changedInputs: [String],
        baselineReasons: [String] = []
    ) {
        self.previousOutcome = previousOutcome
        self.currentOutcome = currentOutcome
        self.reasons = reasons
        self.changedInputs = changedInputs
        self.baselineReasons = baselineReasons
    }

    public var transitionLabel: String {
        "\(previousOutcome.displayName) → \(currentOutcome.displayName)"
    }

    public var isReuseLoss: Bool {
        let reused: Set<TaskResult> = [.fromCache, .upToDate]
        return reused.contains(previousOutcome) && currentOutcome == .executed
    }

    public var reasonSummary: String {
        let specific = reasons.filter { !$0.isEmpty }
        if !specific.isEmpty {
            return specific.joined(separator: ", ")
        }
        return "No execution reason reported by Gradle"
    }

    public var inputSummary: String {
        if !changedInputs.isEmpty {
            return "Gradle reported changed inputs: \(changedInputs.joined(separator: ", "))"
        }
        return "No specific changed input reported"
    }

    public var summary: String {
        if !changedInputs.isEmpty {
            return "\(transitionLabel) · \(reasonSummary) · \(inputSummary)"
        }
        if !reasons.isEmpty {
            return "\(transitionLabel) · \(reasonSummary)"
        }
        return "\(transitionLabel) · No execution reason or changed input reported by Gradle"
    }
}

public struct TaskDelta: Sendable, Hashable, Identifiable {
    public var id: String { path }
    public let path: String
    public let baselineDuration: TimeInterval?
    public let candidateDuration: TimeInterval?
    public let baselineResult: TaskResult?
    public let candidateResult: TaskResult?
    public var reasons: [String] = []
    public var baselineReasons: [String] = []
    public var changedInputs: [String] = []

    public init(
        path: String,
        baselineDuration: TimeInterval?,
        candidateDuration: TimeInterval?,
        baselineResult: TaskResult?,
        candidateResult: TaskResult?
    ) {
        self.path = path
        self.baselineDuration = baselineDuration
        self.candidateDuration = candidateDuration
        self.baselineResult = baselineResult
        self.candidateResult = candidateResult
    }

    public var durationDelta: TimeInterval? {
        guard let baselineDuration, let candidateDuration else { return nil }
        return candidateDuration - baselineDuration
    }

    public var cacheFlipped: Bool {
        guard let baselineResult, let candidateResult, baselineResult != .unknown, candidateResult != .unknown else { return false }
        let cacheLike: Set<TaskResult> = [.fromCache, .upToDate]
        return cacheLike.contains(baselineResult) != cacheLike.contains(candidateResult)
            || (baselineResult == .fromCache) != (candidateResult == .fromCache)
    }

    public var reuseExplanation: ReuseExplanation? {
        guard cacheFlipped, let baselineResult, let candidateResult else { return nil }
        return ReuseExplanation(
            previousOutcome: baselineResult,
            currentOutcome: candidateResult,
            reasons: reasons,
            changedInputs: changedInputs,
            baselineReasons: baselineReasons
        )
    }
}

public struct BuildComparison: Sendable, Hashable {
    public let baseline: BuildRecord
    public let candidate: BuildRecord
    public var hasTaskEvidence = false
    public var traceFindings: [TraceFinding] = []
    public var elapsedChange: ElapsedChange?
    public var canCompareDuration: Bool {
        baseline.eligible && candidate.eligible && baseline.differences(from: candidate).isEmpty
    }
    public let durationDelta: TimeInterval
    public let phaseDeltas: [PhaseDelta]
    public let sharedTaskDeltas: [TaskDelta]
    public let appeared: [ProfileTask]
    public let disappeared: [ProfileTask]
    public let cacheFlips: [TaskDelta]

    public init(
        baseline: BuildRecord,
        candidate: BuildRecord,
        durationDelta: TimeInterval,
        phaseDeltas: [PhaseDelta],
        sharedTaskDeltas: [TaskDelta],
        appeared: [ProfileTask],
        disappeared: [ProfileTask],
        cacheFlips: [TaskDelta]
    ) {
        self.baseline = baseline
        self.candidate = candidate
        self.durationDelta = durationDelta
        self.phaseDeltas = phaseDeltas
        self.sharedTaskDeltas = sharedTaskDeltas
        self.appeared = appeared
        self.disappeared = disappeared
        self.cacheFlips = cacheFlips
    }
}

public struct BuildComparator: Sendable {
    public init() {}

    public func compare(baseline: BuildDetail, candidate: BuildDetail) -> BuildComparison {
        let baseReport = baseline.report
        let candReport = candidate.report
        let left = baseReport?.tasks ?? []
        let right = candReport?.tasks ?? []
        let valid = !left.isEmpty && !right.isEmpty
            && !baseline.record.context.partial && !candidate.record.context.partial
            && Set(left.map(\.path)).count == left.count && Set(right.map(\.path)).count == right.count
        let baseTasks = Dictionary(uniqueKeysWithValues: (valid ? left : []).map { ($0.path, $0) })
        let candTasks = Dictionary(uniqueKeysWithValues: (valid ? right : []).map { ($0.path, $0) })
        let baseKeys = Set(baseTasks.keys)
        let candKeys = Set(candTasks.keys)

        let shared = baseKeys.intersection(candKeys).map { path -> TaskDelta in
            let left = baseTasks[path]!
            let right = candTasks[path]!
            var delta = TaskDelta(
                path: path,
                baselineDuration: left.duration,
                candidateDuration: right.duration,
                baselineResult: left.result,
                candidateResult: right.result
            )
            delta.reasons = right.reasons
            delta.baselineReasons = left.reasons
            delta.changedInputs = right.changedInputs ?? []
            return delta
        }
        .sorted { abs($0.durationDelta ?? 0) > abs($1.durationDelta ?? 0) }

        let appeared = candKeys.subtracting(baseKeys).compactMap { candTasks[$0] }
            .sorted { $0.duration > $1.duration }
        let disappeared = baseKeys.subtracting(candKeys).compactMap { baseTasks[$0] }
            .sorted { $0.duration > $1.duration }
        let flips = shared.filter(\.cacheFlipped)

        let phases: [PhaseDelta]
        if let left = baseReport?.summary, let right = candReport?.summary {
            phases = left.phases.compactMap { lhs in
                guard let rhs = right.phases.first(where: { $0.name == lhs.name }) else { return nil }
                return PhaseDelta(name: lhs.name, baseline: lhs.duration, candidate: rhs.duration)
            }
        } else {
            phases = []
        }

        var result = BuildComparison(
            baseline: baseline.record,
            candidate: candidate.record,
            durationDelta: candidate.record.duration - baseline.record.duration,
            phaseDeltas: phases,
            sharedTaskDeltas: shared,
            appeared: appeared,
            disappeared: disappeared,
            cacheFlips: flips
        )
        result.hasTaskEvidence = valid
        result.traceFindings = TraceFinding.compare(baseline, candidate)
        result.elapsedChange = ElapsedChange(baseline: baseline, candidate: candidate)
        return result
    }
}
