import Foundation

public struct BuildFinding: Sendable, Hashable {
    public enum Kind: Sendable, Hashable {
        case slowerTask, newTask, reran, reuse, before, after, gaps, overlap, hotspot
    }

    public let kind: Kind
    public let title: String
    public let evidence: String
    public var task: String?
    public var previousOutcome: TaskResult?
    public var currentOutcome: TaskResult?
    public var reasons: [String] = []
    public var changedInputs: [String] = []
}

public struct BuildInsights: Sendable {
    public let run: BuildRecord
    public let baseline: [BuildRecord]
    public let median: Double?
    public let threshold: Double?
    public let sustained: Bool
    public private(set) var slowRuns: [BuildRecord] = []
    public private(set) var breakdowns: [ElapsedChange] = []
    public private(set) var traceFindings: [TraceFinding] = []
    public private(set) var findings: [BuildFinding]
    public private(set) var reuse: Double?
    public let changedSettings: [String]
    public let settingsReference: BuildRecord?
    public var slow: Bool { threshold.map { run.duration > $0 } ?? false }

    public var representative: BuildRecord? {
        guard let median else { return nil }
        return baseline.min { abs($0.duration - median) < abs($1.duration - median) }
    }

    private static func limit(_ rows: [BuildRecord]) -> (median: Double, threshold: Double)? {
        guard rows.count >= 5,
              let median = TrendAnalyzer().median(rows.map(\.duration).sorted()),
              let deviation = TrendAnalyzer().median(rows.map { abs($0.duration - median) }.sorted()) else { return nil }
        return (median, median + max(0.5, median * 0.2, 3 * deviation))
    }

    static func timing(for run: BuildRecord, history: [BuildRecord]) -> Self? {
        guard run.eligible else { return nil }
        let earlier = history.filter {
            $0.projectID == run.projectID && $0.startedAt < run.startedAt && $0.eligible
                && $0.requestedTasks == run.requestedTasks && $0.id != run.id
        }.sorted { $0.startedAt > $1.startedAt }
        let matches = earlier.lazy.filter { run.differences(from: $0).isEmpty }.prefix(22)
        var baseline = Array(matches.prefix(20))
        var sustained = false
        // Keep the three suspect runs out of their own reference window.
        let older = Array(matches.dropFirst(2))
        if let limit = limit(older), run.duration > limit.threshold,
           matches.prefix(2).allSatisfy({ $0.duration > limit.threshold }) {
            sustained = true
            baseline = older
        }
        let stats = limit(baseline)
        var result = Self(run: run, baseline: baseline, median: stats?.median, threshold: stats?.threshold,
                    sustained: sustained, findings: [], reuse: nil,
                    changedSettings: earlier.first.map { run.differences(from: $0) } ?? [],
                    settingsReference: earlier.first)
        if result.slow { result.slowRuns = [run] + (sustained ? Array(matches.prefix(2)) : []) }
        return result
    }

    static func analyze(_ current: BuildDetail, history: [BuildRecord],
                        load: (BuildRecord) throws -> BuildDetail) rethrows -> Self? {
        guard var result = timing(for: current.record, history: history) else { return nil }
        guard current.report != nil else { return result }
        let metrics = TrendDashboard.measurements(current)
        result.reuse = metrics[.reuse]
        let prior = try result.baseline.map(load)
        let reference = result.representative.flatMap { typical in prior.first { $0.record.id == typical.id } } ?? prior.first
        result.findings = diagnose(current, metrics: metrics, prior: prior, reference: reference)
        result.traceFindings = TraceFinding.compare(reference, current)
        if result.slow, let reference {
            var recent = [BuildTrace]()
            for run in result.slowRuns {
                let detail = run.id == current.record.id ? current : try load(run)
                if let trace = detail.report?.trace { recent.append(trace) }
                if let change = ElapsedChange(baseline: reference, candidate: detail) {
                    result.breakdowns.append(change)
                }
            }
            let older = prior.compactMap { $0.report?.trace }
            if recent.count == result.slowRuns.count && older.count == prior.count {
                for index in result.traceFindings.indices where result.traceFindings[index].kind == .supplied {
                    let key = String(result.traceFindings[index].name.dropFirst(2))
                    let now = recent.filter { $0.properties.contains(key) }.count
                    let before = older.filter { $0.properties.contains(key) }.count
                    result.traceFindings[index].frequency = "Present in \(now)/\(recent.count) slow runs and \(before)/\(older.count) baseline runs"
                }
            }
        }
        return result
    }

    private static func diagnose(_ current: BuildDetail, metrics: [TrendMetric: Double],
                                 prior: [BuildDetail], reference: BuildDetail? = nil) -> [BuildFinding] {
        guard let tasks = current.report?.tasks, !tasks.isEmpty, !prior.isEmpty,
              Set(tasks.map(\.path)).count == tasks.count else { return [] }
        let reports = prior.compactMap(\.report).filter {
            !$0.tasks.isEmpty && Set($0.tasks.map(\.path)).count == $0.tasks.count
        }
        guard !reports.isEmpty else { return [] }
        let history = Dictionary(grouping: reports.flatMap(\.tasks), by: \.path)
        let referenceTasks = Dictionary(uniqueKeysWithValues: (reference?.report?.tasks ?? []).map { ($0.path, $0) })
        var changes: [(Double, BuildFinding)] = []
        var hotspots: [(Double, BuildFinding)] = []
        var reranFindings: [BuildFinding] = []
        let fullHistory = reports.count == prior.count
        for task in tasks where task.result == .executed {
            let old = history[task.path] ?? []
            let specificReasons = task.reasons.filter { $0 != "Other execution reason" && !$0.isEmpty }
            let reason = specificReasons.first.map { " · " + $0 } ?? ""
            let seconds = DurationFormat.display(task.duration)
            if old.isEmpty, fullHistory, prior.count >= 5, task.duration >= 0.5 {
                changes.append((task.duration, BuildFinding(kind: .newTask, title: task.path,
                    evidence: "\(seconds) · Absent from \(prior.count) earlier matches\(reason)", task: task.path,
                    reasons: task.reasons)))
                continue
            }
            let reused = old.filter { $0.result == .fromCache || $0.result == .upToDate }.count
            if reused > old.count / 2 {
                let upToDateCount = old.filter { $0.result == .upToDate }.count
                let fromCacheCount = old.filter { $0.result == .fromCache }.count
                let refResult = referenceTasks[task.path]?.result
                let previousOutcome: TaskResult
                if refResult == .upToDate || refResult == .fromCache {
                    previousOutcome = refResult!
                } else {
                    previousOutcome = fromCacheCount > upToDateCount ? .fromCache : .upToDate
                }
                let reportedInputs = (task.changedInputs ?? []).filter { !$0.isEmpty }
                let nonEmptyReasons = task.reasons.filter { !$0.isEmpty }
                let reasonText = !nonEmptyReasons.isEmpty ? nonEmptyReasons.joined(separator: ", ") : "No execution reason reported"
                let inputText = reportedInputs.isEmpty
                    ? (task.changedInputs == nil ? " · No specific changed input recorded" : " · No specific changed input reported")
                    : " · Reported input: \(reportedInputs.joined(separator: ", "))"
                let finding = BuildFinding(kind: .reran, title: task.path,
                    evidence: "\(previousOutcome.displayName) → \(task.result.displayName) · \(reasonText)\(inputText) · Executed in \(seconds) · Reused outputs in \(reused) of \(old.count) earlier observations",
                    task: task.path,
                    previousOutcome: previousOutcome,
                    currentOutcome: task.result,
                    reasons: nonEmptyReasons,
                    changedInputs: reportedInputs)
                changes.append((task.duration, finding))
                reranFindings.append(finding)
                continue
            }
            let durations = old.filter { $0.result == .executed }.map(\.duration).sorted()
            guard durations.count >= 5, let median = TrendAnalyzer().median(durations) else { continue }
            if task.duration - median >= max(0.25, median * 0.2) {
                changes.append((task.duration - median, BuildFinding(kind: .slowerTask, title: task.path,
                    evidence: "Slower execution · \(seconds) vs median \(DurationFormat.display(median)) across \(durations.count) earlier executions\(reason)",
                    task: task.path, reasons: task.reasons)))
            } else if median >= 0.5, durations.count * 4 >= prior.count * 3 {
                hotspots.append((median, BuildFinding(kind: .hotspot, title: task.path,
                    evidence: "Frequent work · Executed in \(durations.count) of \(prior.count) earlier matches · Median \(DurationFormat.display(median))",
                    task: task.path)))
            }
        }
        func ranked(_ rows: [(Double, BuildFinding)]) -> [BuildFinding] {
            rows.sorted { $0.0 == $1.0 ? $0.1.title < $1.1.title : $0.0 > $1.0 }.map(\.1)
        }
        let topTasks = ranked(changes).prefix(5)
        var result = Array(topTasks.prefix(1))
        let previous = prior.map { TrendDashboard.measurements($0) }
        for (key, kind) in [(TrendMetric.reuse, BuildFinding.Kind.reuse), (.before, .before), (.after, .after), (.gaps, .gaps)] {
            let values = previous.compactMap { $0[key] }.sorted()
            guard let now = metrics[key], values.count >= 5, let median = TrendAnalyzer().median(values) else { continue }
            let dropped = key == .reuse
            if dropped ? median - now >= 15 : now - median >= max(0.25, median * 0.2) {
                var detail = "\(key.display(now)) · Median \(key.display(median)) across \(values.count) matches. \(key.explanation)"
                let reportedInputs = Array(Set(reranFindings.flatMap(\.changedInputs))).sorted()
                let reranReasons = Array(Set(reranFindings.flatMap(\.reasons))).sorted()
                if key == .reuse {
                    if !reportedInputs.isEmpty {
                        let affected = reranFindings.filter { !$0.changedInputs.isEmpty }.map(\.title).sorted()
                        detail += " Gradle reported changed inputs (\(reportedInputs.joined(separator: ", "))) on \(affected.joined(separator: ", "))."
                    } else if !reranFindings.isEmpty {
                        detail += " No specific changed input was reported by Gradle."
                    }
                }
                result.append(BuildFinding(kind: kind, title: key.rawValue + (dropped ? " fell" : " increased"),
                    evidence: detail,
                    reasons: key == .reuse ? reranReasons : [],
                    changedInputs: key == .reuse ? reportedInputs : []))
            }
        }
        func overlap(_ values: [TrendMetric: Double]) -> Double? {
            guard let work = values[.work], let busy = values[.busy] else { return nil }
            return max(0, work - busy)
        }
        let overlaps = previous.compactMap(overlap).sorted()
        if let now = overlap(metrics), overlaps.count >= 5, let median = TrendAnalyzer().median(overlaps),
           median - now >= max(0.25, median * 0.25) {
            result.append(BuildFinding(kind: .overlap, title: "Less overlapping task work",
                evidence: "\(DurationFormat.display(now)) · Median \(DurationFormat.display(median)) across \(overlaps.count) matches. Sum of task times minus time with active tasks."))
        }
        result.append(contentsOf: topTasks.dropFirst())
        if let hotspot = ranked(hotspots).first { result.append(hotspot) }
        return result
    }
}

extension BuildHistoryStore {
    public func insights(for run: BuildRecord, history: [BuildRecord]) throws -> BuildInsights? {
        try BuildInsights.analyze(detail(for: run), history: history) { row in
            try Task.checkCancellation()
            return try detail(for: row)
        }
    }
}
