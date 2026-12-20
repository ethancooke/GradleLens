import Foundation

/// A timing identity for two observed runs. It cannot predict the effect of removing a task.
public struct ElapsedChange: Sendable, Hashable {
    public struct Part: Sendable, Hashable {
        public enum Kind: Sendable, Hashable {
            case task, reran, overlap, gaps, before, after, other
        }

        public let kind: Kind
        public let delta: Double
        public let title: String
        public let description: String
        public var paths: [String] = []
        public var changedInputs: [String] = []
        public var removed = false
    }

    public let baseline: BuildRecord
    public let candidate: BuildRecord
    public let parts: [Part]
    public var delta: Double { candidate.duration - baseline.duration }

    public init?(baseline a: BuildDetail, candidate b: BuildDetail) {
        guard a.record.eligible, b.record.eligible, a.record.differences(from: b.record).isEmpty,
              let left = Self.intervals(a), let right = Self.intervals(b) else { return nil }
        baseline = a.record
        candidate = b.record
        let old = Dictionary(uniqueKeysWithValues: left.ordered.map { ($0.path, $0) })
        let new = Dictionary(uniqueKeysWithValues: right.ordered.map { ($0.path, $0) })
        var rows: [Part] = []
        var reran: [ProfileTask] = []
        var time = 0.0
        for task in right.ordered {
            let prior = old[task.path]
            let change = task.duration - (prior?.duration ?? 0)
            if task.result == .executed && (prior?.result == .fromCache || prior?.result == .upToDate) {
                time += change
                reran.append(task)
            } else if abs(change) >= 0.001 {
                let previous = prior.map { "\(DurationFormat.display($0.duration)) (\($0.result.displayName))" } ?? "Absent"
                rows.append(Part(kind: .task, delta: change, title: task.path,
                    description: "\(previous) → \(DurationFormat.display(task.duration)) (\(task.result.displayName))",
                    paths: [task.path]))
            }
        }
        for task in left.ordered where new[task.path] == nil && task.duration >= 0.001 {
            rows.append(Part(kind: .task, delta: -task.duration, title: task.path,
                             description: "Only observed in the reference run.", paths: [task.path], removed: true))
        }
        if !reran.isEmpty {
            let changed = reran.filter { $0.reasons.contains("Input changed") }.map(\.path)
            let label = reran.count == 1 ? "1 task ran instead of reusing outputs" : "\(reran.count) tasks ran instead of reusing outputs"
            let reason = changed.isEmpty ? "" : " · Gradle reported changed inputs for \(changed.count) of \(reran.count)"
            let names = reran.prefix(2).map(\.path).joined(separator: ", ") + (reran.count > 2 ? " and \(reran.count - 2) more" : "")
            rows.append(Part(kind: .reran, delta: time, title: label, description: names + reason, paths: reran.map(\.path), changedInputs: changed))
        }

        // Elapsed = task work - overlapping work + gaps + time outside the task span.
        let overlap = (left.work - left.busy) - (right.work - right.busy)
        if abs(overlap) >= 0.001 {
            let pair = overlap > 0 ? Self.separatedPair(left.ordered, new) : nil
            let explanation = pair.map { "\($0[0]) finished by the time \($0[1]) started. They previously ran together." }
                ?? "Overlapping work changed from \(DurationFormat.display(left.work - left.busy)) to \(DurationFormat.display(right.work - right.busy))."
            rows.append(Part(kind: .overlap, delta: overlap, title: overlap > 0 ? "Less work ran in parallel" : "More work ran in parallel",
                             description: explanation, paths: pair ?? []))
        }
        let gap = (right.span - right.busy) - (left.span - left.busy)
        if abs(gap) >= 0.001 {
            rows.append(Part(kind: .gaps, delta: gap, title: "Gaps between tasks", description: TrendMetric.gaps.explanation))
        }
        if a.record.context.basis == .client {
            let start = right.first - left.first
            let end = (b.record.duration - right.first - right.span) - (a.record.duration - left.first - left.span)
            if abs(start) >= 0.001 {
                rows.append(Part(kind: .before, delta: start, title: "Before the first task", description: TrendMetric.before.explanation))
            }
            if abs(end) >= 0.001 {
                rows.append(Part(kind: .after, delta: end, title: "After the last task", description: TrendMetric.after.explanation))
            }
        }
        rows.sort { abs($0.delta) == abs($1.delta) ? $0.title < $1.title : abs($0.delta) > abs($1.delta) }
        let remainder = b.record.duration - a.record.duration - rows.reduce(0) { $0 + $1.delta }
        if abs(remainder) > 0.000001 {
            rows.append(Part(kind: .other, delta: remainder, title: "Smaller changes", description: "Combined sub-millisecond differences."))
        }
        parts = rows
    }

    private static func intervals(_ detail: BuildDetail) -> TaskTiming? {
        guard let tasks = detail.report?.tasks, !tasks.isEmpty, Set(tasks.map(\.path)).count == tasks.count,
              tasks.allSatisfy({ ($0.startOffset ?? -1) >= 0 && $0.duration >= 0 }) else { return nil }
        let timing = TaskTiming(tasks)
        guard timing.first + timing.span <= detail.record.duration + 0.000001 else { return nil }
        if detail.record.context.basis == .span && abs(timing.span - detail.record.duration) > 0.000001 { return nil }
        return timing
    }

    // Track the furthest running task to find an example without enumerating every pair.
    private static func separatedPair(_ earlier: [ProfileTask], _ current: [String: ProfileTask]) -> [String]? {
        var active: ProfileTask?
        var end = 0.0
        var largest = 0.0
        var pair: [String]?
        for task in earlier {
            guard let start = task.startOffset, let now = current[task.path], let position = now.startOffset,
                  task.result == .executed, now.result == .executed, now.duration > 0 else { continue }
            let shared = min(end - start, task.duration)
            if shared > largest, let active, let other = current[active.path], let origin = other.startOffset {
                if origin + other.duration <= position + 0.000001 || position + now.duration <= origin + 0.000001 {
                    largest = shared
                    pair = origin < position ? [other.path, now.path] : [now.path, other.path]
                }
            }
            if start + task.duration > end {
                end = start + task.duration
                active = task
            }
        }
        return pair
    }
}
