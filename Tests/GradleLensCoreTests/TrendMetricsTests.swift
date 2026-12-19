import Foundation
import Testing

@testable import GradleLensCore

@Suite("Trend distributions")
struct TrendMetricsTests {
    @Test func interpolatedPercentiles() throws {
        #expect(TrendPercentiles([]) == nil)
        let summary = try #require(TrendPercentiles((1...100).reversed().map(Double.init)))
        #expect(summary.p50 == 50.5)
        #expect(abs(summary.p90 - 90.1) < 1e-9)
        #expect(abs(summary.p99 - 99.01) < 1e-9)
        let ties = try #require(TrendPercentiles([0, 0, .nan, .infinity]))
        #expect(ties.count == 2 && ties.p99 == 0)
        let singleton = try #require(TrendPercentiles([7]))
        #expect(singleton.count == 1 && singleton.p50 == 7 && singleton.p90 == 7 && singleton.p99 == 7)
    }

    @Test func percentilesUseIndividualObservationsAndBreakAtGaps() throws {
        let first = Date(timeIntervalSince1970: 1_800_000_000)
        let records = [1, 1, 1, 100].enumerated().map { index, value in
            BuildRecord(projectID: "x", startedAt: first.addingTimeInterval(index == 3 ? 3 * 86400 : Double(index)),
                        duration: Double(value), outcome: .succeeded, requestedTasks: ["build"])
        }
        let samples = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0.duration) })
        let series = try #require(MetricSeries(metric: .elapsed, runs: records, samples: samples, resolution: .day))
        #expect(series.summary.p50 == 1)
        #expect(series.buckets.map(\.segment) == [0, 1])
        #expect(series.buckets.map(\.values.count) == [3, 1])
        #expect(series.buckets.map(\.values.p50) == [1, 100])
        #expect(abs(series.summary.p90 - 70.3) < 1e-8)
    }

    @Test func coverageAndIntervals() throws {
        let record = BuildRecord(projectID: "p", startedAt: .now, duration: 12, outcome: .succeeded, requestedTasks: ["build"])
        #expect(TrendDashboard.measurements(.init(record: record, report: nil)) == [.elapsed: 12])
        let tasks = [
            ProfileTask(path: ":a", duration: 4, result: .executed, startOffset: 2),
            ProfileTask(path: ":b", duration: 2, result: .fromCache, startOffset: 3),
            ProfileTask(path: ":c", duration: 1, result: .upToDate, startOffset: 8),
            ProfileTask(path: ":d", duration: 0, result: .skipped, startOffset: 8)
        ]
        let report = ProfileReport(sourcePath: "", startedAt: record.startedAt, requestedTasks: record.requestedTasks,
                                   summary: ProfileSummary(totalBuildTime: 12, startup: 0, settingsAndBuildSrc: 0, loadingProjects: 0,
                                                           configuringProjects: 0, artifactTransforms: 0, taskExecution: 0, available: []),
                                   configuration: [], dependencyResolution: [], artifactTransforms: [], projectTotals: [], tasks: tasks)
        let values = TrendDashboard.measurements(.init(record: record, report: report), task: ":b")
        #expect(values[.work] == 7 && values[.span] == 7 && values[.busy] == 5)
        #expect(values[.before] == 2 && values[.gaps] == 2 && values[.after] == 3)
        #expect(values[.restore] == 2 && values[.checking] == 1 && values[.execution] == 4)
        #expect(values[.tasks] == 4 && values[.individual] == 2)
        #expect(values[.reuse] == 200.0 / 3)
        #expect(values[.configuration] == nil)
    }

    @Test func simulatedDashboard() async throws {
        let store = try await TrendSample.makeHistory()
        let records = try await store.builds(forProjectID: TrendSample.projectID)
        #expect(records.count == 4032)
        let snapshot = TrendAnalyzer().snapshot(in: records, commandKey: TrendSample.command, range: .init(preset: .all), branch: nil)
        let dashboard = try await store.trendDashboard(runs: snapshot.runs, resolution: .day, task: ":core:compileKotlin")
        let chart = try #require(dashboard.series.first { $0.metric == .elapsed })
        #expect(snapshot.stats.failed == 135 && chart.summary.count == 2385)
        #expect(chart.summary.p50 == snapshot.stats.medianDuration)
        #expect(chart.buckets.count == 21)
        #expect(dashboard.volume.count == 21)
        #expect(dashboard.volume.reduce(0) { $0 + $1.outcomes[.failed, default: 0] } == 135)
        #expect(chart.buckets.allSatisfy { $0.values.count >= 100 })
        #expect(chart.buckets[10].values.p50 > chart.buckets[2].values.p50 + 5)
        #expect(chart.buckets[20].values.p99 > chart.buckets[10].values.p99)
        #expect(dashboard.series.count == 16)
        for row in dashboard.series {
            #expect(row.summary.p50 <= row.summary.p90 && row.summary.p90 <= row.summary.p99)
            #expect(row.buckets.map(\.values.count).reduce(0, +) == row.summary.count)
        }
        let profiles = records.filter { $0.context.basis == .profile }
        let phases = try await store.trendDashboard(runs: profiles, resolution: .day, profiles: true)
        #expect(phases.series.count == 7 && phases.included == 336)
        #expect(phases.series.contains { $0.metric == .configuration })
        #expect(phases.series.allSatisfy { $0.metric != .elapsed })
        let excluded = try await store.trendDashboard(runs: profiles, resolution: .day)
        #expect(excluded.series.isEmpty)
    }
}
