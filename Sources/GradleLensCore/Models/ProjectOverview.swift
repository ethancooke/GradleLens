import Foundation

public struct ProjectOverview: Sendable {
    public struct Failure: Identifiable, Sendable {
        public var id: [String] { [latest.commandKey, task] }
        public let task: String
        public let latest: BuildRecord
        public let count: Int
    }

    public struct Command: Identifiable, Sendable {
        public var id: String { key }
        public let key: String
        public let count: Int
        public let elapsed: Double
    }

    public let runs: [BuildRecord]
    public let slowCommands: [BuildInsights]
    public let failures: [Failure]
    public let commands: [Command]
    public let failed: Int
    public let unknown: Int
    public let elapsed: Double
    public let clientCount: Int
    public let matched: [BuildRecord]
    public let series: MetricSeries?
    public let focus: String?

    public init(history: [BuildRecord], projectID: String, command: String?, range: TrendRange, now: Date = .now) {
        let bounds = range.bounds(now: now)
        let rows = history.filter {
            $0.projectID == projectID && $0.startedAt >= (bounds.start ?? .distantPast) && $0.startedAt <= (bounds.end ?? now)
        }.sorted { $0.startedAt > $1.startedAt }
        runs = rows
        failed = rows.filter { $0.outcome == .failed }.count
        unknown = rows.filter { $0.outcome == .unknown }.count
        let clients = rows.filter { $0.context.basis == .client && !$0.context.partial }
        clientCount = clients.count
        elapsed = clients.reduce(0) { $0 + $1.duration }
        commands = Dictionary(grouping: clients, by: \.commandKey).map { key, records in
            Command(key: key, count: records.count, elapsed: records.reduce(0) { $0 + $1.duration })
        }.sorted { $0.elapsed == $1.elapsed ? $0.key < $1.key : $0.elapsed > $1.elapsed }

        var groups: [[String]: [BuildRecord]] = [:]
        for row in rows where row.outcome == .failed && !row.context.partial && [.client, .span].contains(row.context.basis) {
            for path in Set(row.context.failedTasks) {
                groups[[row.commandKey, path], default: []].append(row)
            }
        }
        failures = groups.compactMap { key, rows in
            guard rows.count >= 2, let latest = rows.first else { return nil }
            return Failure(task: key[1], latest: latest, count: rows.count)
        }.sorted { $0.count == $1.count ? $0.id.lexicographicallyPrecedes($1.id) : $0.count > $1.count }

        let eligible = rows.filter(\.eligible)
        let available = Dictionary(grouping: eligible, by: \.commandKey)
        let earlier = Dictionary(grouping: history.filter { $0.projectID == projectID && $0.eligible }, by: \.commandKey)
        slowCommands = available.compactMap { key, records -> BuildInsights? in
            guard let last = records.first else { return nil }
            let summary = BuildInsights.timing(for: last, history: earlier[key] ?? [])
            return summary?.slow == true ? summary : nil
        }.sorted { $0.run.startedAt > $1.run.startedAt }
        let key = command ?? slowCommands.first?.run.commandKey ?? commands.first(where: { available[$0.key] != nil })?.key
            ?? eligible.first?.commandKey ?? rows.first?.commandKey
        focus = key
        let cohort = TrendAnalyzer().cohort(rows.filter { $0.commandKey == key }.reversed())
        matched = cohort
        series = MetricSeries(metric: cohort.last?.context.basis == .span ? .span : .elapsed,
                              runs: cohort, samples: Dictionary(cohort.map { ($0.id, $0.duration) }, uniquingKeysWith: { a, _ in a }),
                              resolution: .day)
    }
}

extension BuildHistoryStore {
    public func overview(history: [BuildRecord], projectID: String, command: String?, range: TrendRange) throws
        -> (ProjectOverview, BuildInsights?) {
        let result = ProjectOverview(history: history, projectID: projectID, command: command, range: range)
        guard let run = result.matched.last else { return (result, nil) }
        return (result, try insights(for: run, history: history))
    }
}
