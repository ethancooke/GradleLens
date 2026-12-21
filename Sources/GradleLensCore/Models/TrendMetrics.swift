import Foundation

public enum TrendResolution: String, CaseIterable, Sendable {
    case hour = "Hour"
    case day = "Day"
    case week = "Week"
    case month = "Month"

    public var component: Calendar.Component {
        switch self {
        case .hour: .hour
        case .day: .day
        case .week: .weekOfYear
        case .month: .month
        }
    }
}

public enum TrendMetric: String, CaseIterable, Identifiable, Sendable {
    case elapsed = "Build time"
    case before = "Before first task"
    case span = "Task span"
    case busy = "Time with active tasks"
    case gaps = "Gaps between tasks"
    case after = "After last task"
    case work = "Serial task time"
    case execution = "Executed task time"
    case restore = "From-cache task time"
    case checking = "Up-to-date task time"
    case tasks = "Task count"
    case executed = "Executed tasks"
    case restored = "From-cache tasks"
    case current = "Up-to-date tasks"
    case reuse = "Task reuse"
    case profile = "Profile total"
    case startup = "Startup"
    case settings = "Settings and buildSrc"
    case loading = "Loading Projects"
    case configuration = "Configuring Projects"
    case transforms = "Artifact Transforms"
    case taskExecution = "Task Execution"
    case individual = "Selected task"

    public var id: String { rawValue }
    public var unit: String {
        switch self {
        case .reuse: "Percent"
        case .tasks, .executed, .restored, .current: "Tasks"
        default: "Seconds"
        }
    }

    public func display(_ value: Double) -> String {
        switch self {
        case .reuse: value.formatted(.number.precision(.fractionLength(0...1))) + "%"
        case .tasks, .executed, .restored, .current: value.formatted(.number.precision(.fractionLength(0...2)))
        default: DurationFormat.display(value)
        }
    }

    public var explanation: String {
        switch self {
        case .elapsed: "Client start to exit, including startup and shutdown."
        case .before: "Client start to first recorded task. Includes startup, configuration and other work."
        case .after: "Last recorded task finish to client exit."
        case .span: "First task start to last task finish, including gaps."
        case .busy: "Time covered by at least one task. Overlap counts once."
        case .gaps: "Time within the task span with no observed task running."
        case .work: "Sum of task durations, including tasks that overlap."
        case .execution: "Sum of durations for tasks Gradle marked executed."
        case .restore: "Sum of task durations for restored outputs. Includes other task overhead."
        case .checking: "Sum of task durations for tasks Gradle marked up to date."
        case .tasks: "Number of recorded tasks per run."
        case .executed: "Number of executed tasks per run."
        case .restored: "Number of tasks restored from a build cache per run."
        case .current: "Number of up-to-date tasks per run."
        case .reuse: "Up-to-date plus from-cache tasks as a percentage of executed, up-to-date and from-cache tasks. Skipped tasks are excluded."
        case .individual: "Recorded time for the selected task, including reuse. Runs without that task are omitted."
        default: "Reported by Gradle HTML profiles. Completion can be unverified. Missing measurements are excluded."
        }
    }
}

public struct TrendPercentiles: Sendable, Equatable {
    public let count: Int
    public let p50, p90, p99: Double

    public init?(_ values: [Double]) {
        let ordered = values.filter(\.isFinite).sorted()
        let analyzer = TrendAnalyzer()
        guard let median = analyzer.percentile(ordered, 0.50),
              let high = analyzer.percentile(ordered, 0.90),
              let tail = analyzer.percentile(ordered, 0.99) else { return nil }
        count = ordered.count
        p50 = median
        p90 = high
        p99 = tail
    }
}

public struct TrendBucket: Identifiable, Sendable {
    public var id: Date { interval.start }
    public let interval: DateInterval
    public let segment: Int
    public let values: TrendPercentiles
}

public struct MetricSeries: Identifiable, Sendable {
    public var id: TrendMetric { metric }
    public let metric: TrendMetric
    public let summary: TrendPercentiles
    public let buckets: [TrendBucket]
    public let samples: [UUID: Double]

    public init?(metric: TrendMetric, runs: [BuildRecord], samples: [UUID: Double],
                 resolution: TrendResolution, calendar: Calendar = .current) {
        var groups: [DateInterval: [Double]] = [:]
        for run in runs {
            guard let value = samples[run.id], value.isFinite,
                  let interval = calendar.dateInterval(of: resolution.component, for: run.startedAt) else { continue }
            groups[interval, default: []].append(value)
        }
        guard let summary = TrendPercentiles(groups.values.flatMap { $0 }) else { return nil }
        self.metric = metric
        self.summary = summary
        self.samples = samples
        var previousEnd: Date?
        var segment = 0
        buckets = groups.keys.sorted { $0.start < $1.start }.compactMap { interval in
            guard let values = TrendPercentiles(groups[interval] ?? []) else { return nil }
            if let previousEnd, interval.start > previousEnd { segment += 1 }
            previousEnd = interval.end
            return TrendBucket(interval: interval, segment: segment, values: values)
        }
    }
}

public struct BuildVolume: Sendable, Identifiable {
    public var id: Date { interval.start }
    public let interval: DateInterval
    public let outcomes: [BuildOutcome: Int]
}

public struct TrendDashboard: Sendable {
    public let volume: [BuildVolume]
    public let series: [MetricSeries]
    public let tasks: [String]
    public let anchor: BuildRecord?
    public let included: Int
    public let profiles: Bool
    public let cumulativeTime: Double
    public let cacheTrends: CacheTrendSummary?

    public init(
        volume: [BuildVolume],
        series: [MetricSeries],
        tasks: [String],
        anchor: BuildRecord?,
        included: Int,
        profiles: Bool,
        cumulativeTime: Double,
        cacheTrends: CacheTrendSummary? = nil
    ) {
        self.volume = volume
        self.series = series
        self.tasks = tasks
        self.anchor = anchor
        self.included = included
        self.profiles = profiles
        self.cumulativeTime = cumulativeTime
        self.cacheTrends = cacheTrends
    }

    public static func measurements(_ detail: BuildDetail, task: String? = nil) -> [TrendMetric: Double] {
        let run = detail.record
        if run.context.basis == .profile {
            guard run.outcome != .failed else { return [:] }
            var values: [TrendMetric: Double] = [.profile: run.duration]
            for phase in detail.report?.summary.phases ?? [] {
                if let key = TrendMetric(rawValue: phase.name) { values[key] = phase.duration }
            }
            return values
        }
        guard run.eligible else { return [:] }
        var values: [TrendMetric: Double] = run.context.basis == .client ? [.elapsed: run.duration] : [.span: run.duration]
        guard let report = detail.report, !report.tasks.isEmpty else { return values }
        let timing = TaskTiming(report.tasks)
        if timing.ordered.count == report.tasks.count {
            values[.span] = timing.span
            values[.busy] = timing.busy
            values[.gaps] = max(0, timing.span - timing.busy)
            if run.context.basis == .client {
                values[.before] = timing.first
                values[.after] = max(0, run.duration - timing.first - timing.span)
            }
        }
        values[.tasks] = Double(report.tasks.count)
        values[.work] = report.tasks.reduce(0) { $0 + $1.duration }
        if let task { values[.individual] = report.tasks.first { $0.path == task }?.duration }
        let counts = report.taskCountsByResult
        guard counts[.unknown] == nil else { return values }
        let executed = Double(counts[.executed, default: 0])
        let restored = Double(counts[.fromCache, default: 0])
        let current = Double(counts[.upToDate, default: 0])
        values[.executed] = executed
        values[.restored] = restored
        values[.current] = current
        let denominator = executed + restored + current
        if denominator > 0 { values[.reuse] = (restored + current) * 100 / denominator }
        for (outcome, key) in [(TaskResult.executed, TrendMetric.execution), (.fromCache, .restore), (.upToDate, .checking)] {
            values[key] = report.tasks.reduce(0) { $0 + ($1.result == outcome ? $1.duration : 0) }
        }
        return values
    }
}

extension BuildHistoryStore {
    public func trendDashboard(runs: [BuildRecord], resolution: TrendResolution, task: String? = nil,
                               profiles: Bool = false) throws -> TrendDashboard {
        let ordered = runs.sorted { $0.startedAt < $1.startedAt }
        let matched: [BuildRecord]
        if profiles, let anchor = ordered.last(where: { $0.context.basis == .profile && $0.outcome != .failed }) {
            matched = ordered.filter { $0.outcome != .failed && anchor.differences(from: $0).isEmpty }
        } else {
            matched = profiles ? [] : TrendAnalyzer().cohort(ordered)
        }
        var data: [TrendMetric: [UUID: Double]] = [:]
        var paths = Set<String>()
        var matchedDetails: [BuildDetail] = []
        for run in matched {
            try Task.checkCancellation()
            let detail = try self.detail(for: run)
            if !profiles {
                matchedDetails.append(detail)
                if let report = detail.report {
                    paths.formUnion(report.tasks.map(\.path))
                }
            }
            for (metric, value) in TrendDashboard.measurements(detail, task: task) {
                data[metric, default: [:]][run.id] = value
            }
        }
        let series = TrendMetric.allCases.compactMap { metric -> MetricSeries? in
            guard let samples = data[metric] else { return nil }
            return MetricSeries(metric: metric, runs: matched, samples: samples, resolution: resolution)
        }
        let calendar = Calendar.current
        var counts: [DateInterval: [BuildOutcome: Int]] = [:]
        for run in ordered {
            guard let bucket = calendar.dateInterval(of: resolution.component, for: run.startedAt) else { continue }
            counts[bucket, default: [:]][run.outcome, default: 0] += 1
        }
        let volume = counts.map { BuildVolume(interval: $0.key, outcomes: $0.value) }.sorted { $0.id < $1.id }
        let cacheTrends = (!profiles && !matchedDetails.isEmpty)
            ? CacheTrendAnalyzer.analyze(details: matchedDetails)
            : nil
        return TrendDashboard(volume: volume, series: series, tasks: paths.sorted(), anchor: matched.last, included: matched.count,
                              profiles: profiles, cumulativeTime: matched.reduce(0) { $0 + $1.duration }, cacheTrends: cacheTrends)
    }
}
