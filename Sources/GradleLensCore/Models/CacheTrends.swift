import Foundation

public struct CacheTrendObservation: Sendable, Equatable {
    public let runID: UUID
    public let startedAt: Date
    public let upToDateTasks: Int
    public let fromCacheTasks: Int
    public let executedTasks: Int
    public let skippedTasks: Int
    public let observedCacheHits: Int?
    public let observedCacheMisses: Int?
    public let tasks: [ProfileTask]

    public init(
        runID: UUID,
        startedAt: Date,
        upToDateTasks: Int,
        fromCacheTasks: Int,
        executedTasks: Int,
        skippedTasks: Int = 0,
        observedCacheHits: Int? = nil,
        observedCacheMisses: Int? = nil,
        tasks: [ProfileTask] = []
    ) {
        self.runID = runID
        self.startedAt = startedAt
        self.upToDateTasks = upToDateTasks
        self.fromCacheTasks = fromCacheTasks
        self.executedTasks = executedTasks
        self.skippedTasks = skippedTasks
        self.observedCacheHits = observedCacheHits
        self.observedCacheMisses = observedCacheMisses
        self.tasks = tasks
    }
}

public struct EstimatedWorkSaving: Sendable, Equatable {
    public let totalWorkSaved: TimeInterval
    public let perRunMedianWorkSaved: TimeInterval
    public let comparableTaskCount: Int
    public let unmatchedRestoredTaskCount: Int
    public let uncertaintyLabel: String

    public init(
        totalWorkSaved: TimeInterval,
        perRunMedianWorkSaved: TimeInterval,
        comparableTaskCount: Int,
        unmatchedRestoredTaskCount: Int,
        uncertaintyLabel: String
    ) {
        self.totalWorkSaved = totalWorkSaved
        self.perRunMedianWorkSaved = perRunMedianWorkSaved
        self.comparableTaskCount = comparableTaskCount
        self.unmatchedRestoredTaskCount = unmatchedRestoredTaskCount
        self.uncertaintyLabel = uncertaintyLabel
    }
}

public struct CacheTrendSummary: Sendable, Equatable {
    public let totalRuns: Int
    public let reuseRatePercent: TrendPercentiles?
    public let reuseSampleCount: Int
    public let reuseCoverage: Double
    public let hitRatePercent: TrendPercentiles?
    public let observedHitCount: Int
    public let observedMissCount: Int
    public let hitRateSampleCount: Int
    public let hitRateCoverage: Double
    public let hitRateUnavailableReason: String?
    public let estimatedWorkSaving: EstimatedWorkSaving?

    public init(
        totalRuns: Int,
        reuseRatePercent: TrendPercentiles?,
        reuseSampleCount: Int,
        reuseCoverage: Double,
        hitRatePercent: TrendPercentiles?,
        observedHitCount: Int,
        observedMissCount: Int,
        hitRateSampleCount: Int,
        hitRateCoverage: Double,
        hitRateUnavailableReason: String?,
        estimatedWorkSaving: EstimatedWorkSaving?
    ) {
        self.totalRuns = totalRuns
        self.reuseRatePercent = reuseRatePercent
        self.reuseSampleCount = reuseSampleCount
        self.reuseCoverage = reuseCoverage
        self.hitRatePercent = hitRatePercent
        self.observedHitCount = observedHitCount
        self.observedMissCount = observedMissCount
        self.hitRateSampleCount = hitRateSampleCount
        self.hitRateCoverage = hitRateCoverage
        self.hitRateUnavailableReason = hitRateUnavailableReason
        self.estimatedWorkSaving = estimatedWorkSaving
    }
}

public struct CacheTrendAnalyzer: Sendable {
    public static let lowSampleBaselineThreshold = 5

    public init() {}

    public static func observe(_ detail: BuildDetail) -> CacheTrendObservation? {
        guard detail.record.eligible, let report = detail.report, !report.tasks.isEmpty else {
            return nil
        }
        let counts = report.taskCountsByResult
        guard counts[.unknown] == nil else { return nil }
        // Schema v2/v3 reports record from-cache restorations, not cache lookups/misses.
        return CacheTrendObservation(
            runID: detail.record.id,
            startedAt: detail.record.startedAt,
            upToDateTasks: counts[.upToDate, default: 0],
            fromCacheTasks: counts[.fromCache, default: 0],
            executedTasks: counts[.executed, default: 0],
            skippedTasks: counts[.skipped, default: 0],
            observedCacheHits: counts[.fromCache, default: 0],
            observedCacheMisses: nil,
            tasks: report.tasks
        )
    }

    public static func analyze(
        details: [BuildDetail] = [],
        observations: [CacheTrendObservation]? = nil,
        minExecutedSamples: Int = 1
    ) -> CacheTrendSummary {
        let activeObservations = observations ?? details.compactMap(observe)
        let totalRuns = max(details.count, activeObservations.count)

        var reuseValues: [Double] = []
        var hitRateValues: [Double] = []
        var observedHitCount = 0
        var observedMissCount = 0
        var sawBothHitAndMissFields = false

        for observation in activeObservations {
            if observation.executedTasks >= 0,
               observation.upToDateTasks >= 0,
               observation.fromCacheTasks >= 0 {
                let denominator = observation.executedTasks + observation.upToDateTasks + observation.fromCacheTasks
                if denominator > 0 {
                    let reused = observation.upToDateTasks + observation.fromCacheTasks
                    reuseValues.append(Double(reused) * 100.0 / Double(denominator))
                }
            }

            if let hits = observation.observedCacheHits,
               let misses = observation.observedCacheMisses,
               hits >= 0,
               misses >= 0 {
                sawBothHitAndMissFields = true
                let lookups = hits + misses
                if lookups > 0 {
                    observedHitCount += hits
                    observedMissCount += misses
                    hitRateValues.append(Double(hits) * 100.0 / Double(lookups))
                }
            }
        }

        let reuseRatePercent = TrendPercentiles(reuseValues)
        let reuseSampleCount = reuseRatePercent?.count ?? 0
        let reuseCoverage = totalRuns > 0 ? Double(reuseSampleCount) / Double(totalRuns) : 0

        let hitRatePercent = TrendPercentiles(hitRateValues)
        let hitRateSampleCount = hitRatePercent?.count ?? 0
        let hitRateCoverage = totalRuns > 0 ? Double(hitRateSampleCount) / Double(totalRuns) : 0

        let hitRateUnavailableReason: String?
        if hitRatePercent != nil {
            hitRateUnavailableReason = nil
        } else if totalRuns == 0 || activeObservations.isEmpty {
            hitRateUnavailableReason = "No eligible runs with task outcomes in this cohort."
        } else if sawBothHitAndMissFields {
            hitRateUnavailableReason = "No cache lookups were observed in these runs."
        } else {
            hitRateUnavailableReason = "Cache misses are not observed in these runs. Executed tasks are not counted as misses, and up-to-date tasks are not counted as cache hits."
        }

        let estimatedWorkSaving = estimateWorkSaving(
            observations: activeObservations,
            minExecutedSamples: max(1, minExecutedSamples)
        )

        return CacheTrendSummary(
            totalRuns: totalRuns,
            reuseRatePercent: reuseRatePercent,
            reuseSampleCount: reuseSampleCount,
            reuseCoverage: reuseCoverage,
            hitRatePercent: hitRatePercent,
            observedHitCount: observedHitCount,
            observedMissCount: observedMissCount,
            hitRateSampleCount: hitRateSampleCount,
            hitRateCoverage: hitRateCoverage,
            hitRateUnavailableReason: hitRateUnavailableReason,
            estimatedWorkSaving: estimatedWorkSaving
        )
    }

    private static func estimateWorkSaving(
        observations: [CacheTrendObservation],
        minExecutedSamples: Int
    ) -> EstimatedWorkSaving? {
        let trendAnalyzer = TrendAnalyzer()
        var executedDurationsByTask: [String: [TimeInterval]] = [:]

        for observation in observations {
            for task in observation.tasks where task.result == .executed && task.duration.isFinite && task.duration >= 0 {
                executedDurationsByTask[task.path, default: []].append(task.duration)
            }
        }

        var baselineMedianByTask: [String: TimeInterval] = [:]
        var baselineSampleCountByTask: [String: Int] = [:]
        for (path, durations) in executedDurationsByTask where durations.count >= minExecutedSamples {
            let sorted = durations.sorted()
            if let median = trendAnalyzer.median(sorted) {
                baselineMedianByTask[path] = median
                baselineSampleCountByTask[path] = sorted.count
            }
        }

        var comparableTasks = Set<String>()
        var unmatchedRestoredTasks = Set<String>()
        var totalWorkSaved: TimeInterval = 0
        var perRunSavings: [TimeInterval] = []
        var hasLowSampleBaseline = false

        for observation in observations {
            var runSaving: TimeInterval = 0
            var runHadComparableTask = false

            for task in observation.tasks where task.result == .fromCache && task.duration.isFinite && task.duration >= 0 {
                if let baselineMedian = baselineMedianByTask[task.path] {
                    comparableTasks.insert(task.path)
                    runHadComparableTask = true
                    runSaving += max(0, baselineMedian - task.duration)
                    if baselineSampleCountByTask[task.path, default: 0] < lowSampleBaselineThreshold {
                        hasLowSampleBaseline = true
                    }
                } else {
                    unmatchedRestoredTasks.insert(task.path)
                }
            }

            if runHadComparableTask {
                totalWorkSaved += runSaving
                perRunSavings.append(runSaving)
            }
        }

        guard !comparableTasks.isEmpty,
              let perRunMedianWorkSaved = trendAnalyzer.median(perRunSavings.sorted()) else {
            return nil
        }

        var uncertaintyParts = [
            "Estimate · based on median executed task time (parallel task savings cannot be added up as elapsed wall-clock time saved)"
        ]
        if hasLowSampleBaseline {
            uncertaintyParts.append("Low-sample baseline (fewer than \(lowSampleBaselineThreshold) executed runs for some tasks)")
        }
        if !unmatchedRestoredTasks.isEmpty {
            let count = unmatchedRestoredTasks.count
            let noun = count == 1 ? "task" : "tasks"
            uncertaintyParts.append("\(count) restored \(noun) excluded without an executed baseline")
        }

        return EstimatedWorkSaving(
            totalWorkSaved: totalWorkSaved,
            perRunMedianWorkSaved: perRunMedianWorkSaved,
            comparableTaskCount: comparableTasks.count,
            unmatchedRestoredTaskCount: unmatchedRestoredTasks.count,
            uncertaintyLabel: uncertaintyParts.joined(separator: " · ")
        )
    }
}
