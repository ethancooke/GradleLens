import Foundation

public struct TrendAnalyzer: Sendable {
    public init() {}

    public func commands(in builds: [BuildRecord]) -> [CommandSeries] {
        let grouped = Dictionary(grouping: builds, by: \.commandKey)
        return grouped.map { key, rows in
            let ordered = rows.sorted { $0.startedAt < $1.startedAt }
            let stats = statistics(for: ordered)
            return CommandSeries(
                key: key,
                runCount: ordered.count,
                latestAt: ordered.last?.startedAt ?? .distantPast,
                failureRate: stats.failureRate,
                medianDuration: stats.medianDuration,
                recentDurations: Array(cohort(ordered).suffix(24).map(\.duration))
            )
        }
        .sorted { lhs, rhs in
            if lhs.latestAt != rhs.latestAt { return lhs.latestAt > rhs.latestAt }
            return lhs.runCount > rhs.runCount
        }
    }

    public func snapshot(
        in builds: [BuildRecord],
        commandKey: String,
        range: TrendRange,
        branch: String?,
        now: Date = .now
    ) -> TrendSnapshot {
        let bounds = range.bounds(now: now)
        let runs = builds
            .filter { $0.commandKey == commandKey }
            .filter { $0.startedAt >= (bounds.start ?? .distantPast) && $0.startedAt <= (bounds.end ?? .distantFuture) }
            .filter { record in
                guard let branch, !branch.isEmpty else { return true }
                return record.gitBranch == branch
            }
            .sorted { $0.startedAt < $1.startedAt }
        let branches = Set(builds.filter { $0.commandKey == commandKey }.compactMap(\.gitBranch))
            .sorted()
        return TrendSnapshot(
            commandKey: commandKey,
            range: range,
            runs: runs,
            stats: statistics(for: runs),
            branches: branches
        )
    }

    public func statistics(for runs: [BuildRecord]) -> TrendStats {
        let succeeded = runs.filter { $0.outcome == .succeeded }.count
        let failed = runs.filter { $0.outcome == .failed }.count
        let unknown = runs.filter { $0.outcome == .unknown }.count
        let matched = cohort(runs)
        let durations = matched.map(\.duration).sorted()
        let prior = matched.dropLast().suffix(20).map(\.duration).sorted()
        let latest = matched.last?.id == runs.last?.id ? matched.last?.duration : nil
        let delta = latest.flatMap { value in prior.count >= 5 ? median(prior).map { value - $0 } : nil }
        var stats = TrendStats(
            count: runs.count, succeeded: succeeded, failed: failed, unknown: unknown,
            failureRate: Double(failed) / Double(max(1, succeeded + failed)),
            minDuration: durations.first, maxDuration: durations.last,
            medianDuration: median(durations),
            p95Duration: durations.count >= 20 ? percentile(durations, 0.95) : nil,
            latestDuration: latest, latestVsMedian: delta
        )
        stats.included = matched.count
        stats.basis = matched.last?.context.basis
        if durations.count >= 5 {
            stats.lowerQuartile = percentile(durations, 0.25)
            stats.upperQuartile = percentile(durations, 0.75)
        }
        return stats
    }

    public func cohort(_ runs: [BuildRecord]) -> [BuildRecord] {
        guard let anchor = runs.last(where: \.eligible) else { return [] }
        return runs.filter { $0.eligible && anchor.differences(from: $0).isEmpty }
    }

    public func percentile(_ sorted: [TimeInterval], _ fraction: Double) -> TimeInterval? {
        guard !sorted.isEmpty else { return nil }
        guard fraction.isFinite else { return nil }
        if sorted.count == 1 { return sorted[0] }
        let clamped = min(max(fraction, 0), 1)
        // Linear interpolation (type 7) keeps P50 identical to the ordinary sample median.
        let position = Double(sorted.count - 1) * clamped
        let lower = Int(position)
        let upper = min(sorted.count - 1, lower + 1)
        return sorted[lower] + (sorted[upper] - sorted[lower]) * (position - Double(lower))
    }

    public func median(_ sorted: [TimeInterval]) -> TimeInterval? {
        guard !sorted.isEmpty else { return nil }
        let mid = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return (sorted[mid - 1] + sorted[mid]) / 2
        }
        return sorted[mid]
    }
}
