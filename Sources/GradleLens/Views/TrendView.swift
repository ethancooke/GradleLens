import Charts
import GradleLensCore
import SwiftUI

private struct TrendRequest: Equatable {
    let runs: [BuildRecord]
    let resolution: TrendResolution
    let task: String?
    let profiles: Bool
}

struct TrendView: View {
    @Bindable var viewModel: AppViewModel
    @State private var dashboard: TrendDashboard?
    @State private var problem: String?
    @State private var slowestFirst = false
    @State private var page = 1

    var body: some View {
        Group {
            if let snapshot = viewModel.trendSnapshot {
                let request = TrendRequest(
                    runs: snapshot.runs, resolution: viewModel.trendResolution, task: viewModel.trendTask,
                    profiles: viewModel.trendSource == .profile ||
                        (viewModel.trendSource == nil && snapshot.runs.allSatisfy { $0.context.basis == .profile })
                )
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 16) {
                            filters(snapshot).id("top")
                            if let dashboard {
                                overview(snapshot, dashboard)
                                if let current = dashboard.series.first(where: { $0.metric == viewModel.trendMetric }) ?? dashboard.series.first {
                                    chart(current, snapshot: snapshot, dashboard: dashboard, scroll: scroll)
                                    breakdown(dashboard, current: current, scroll: scroll)
                                } else {
                                    Text("No matching measurements. Check the source, branch and date range or capture a successful run.")
                                        .foregroundStyle(.secondary)
                                }
                                if let cacheTrends = dashboard.cacheTrends {
                                    cacheAndReuse(cacheTrends)
                                }
                                if !dashboard.volume.isEmpty { volume(dashboard) }
                                runs(snapshot, dashboard: dashboard).id("runs")
                            } else if let problem {
                                Text(problem).foregroundStyle(.red)
                            } else {
                                ProgressView("Calculating distributions…").padding()
                            }
                        }.padding(20)
                    }
                    .onChange(of: snapshot.commandKey) { _, _ in scroll.scrollTo("top", anchor: .top) }
                }
                .task(id: request) {
                    dashboard = nil
                    problem = nil
                    page = 1
                    do {
                        let result = try await viewModel.dashboard(for: request.runs, resolution: request.resolution,
                                                                  task: request.task, profiles: request.profiles)
                        guard !Task.isCancelled else { return }
                        if !result.series.contains(where: { $0.metric == viewModel.trendMetric }) {
                            viewModel.trendMetric = result.series.first?.metric ?? .elapsed
                        }
                        dashboard = result
                    } catch {
                        if !Task.isCancelled { problem = error.localizedDescription }
                    }
                }
            } else {
                EmptyStateView(systemImage: "chart.xyaxis.line", title: "No runs to chart",
                               message: "Capture a build or open sample trends to explore the charts.")
            }
        }
        .navigationTitle("Trends")
        .onChange(of: viewModel.trendRange) { _, _ in viewModel.trendSelection = nil }
        .onChange(of: viewModel.trendResolution) { _, _ in viewModel.trendSelection = nil }
        .onChange(of: viewModel.trendSource) { _, _ in
            viewModel.trendBranch = nil
            viewModel.trendSelection = nil
        }
        .onChange(of: viewModel.trendBranch) { _, _ in viewModel.trendSelection = nil }
        .onChange(of: viewModel.trendSelection) { _, _ in page = 1 }
    }

    private func filters(_ snapshot: TrendSnapshot) -> some View {
        let sources = Set(viewModel.builds.filter { $0.commandKey == snapshot.commandKey }.map(\.context.basis))
        return VStack(alignment: .leading, spacing: 10) {
            Text(snapshot.commandKey).font(.title2.bold()).textSelection(.enabled)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 14)], alignment: .leading) {
                Picker("Range", selection: $viewModel.trendRange.preset) {
                    ForEach(TrendPreset.allCases) { Text($0.displayName).tag($0) }
                }
                Picker("Group by", selection: $viewModel.trendResolution) {
                    ForEach(TrendResolution.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                if !snapshot.branches.isEmpty {
                    Picker("Branch", selection: $viewModel.trendBranch) {
                        Text("All branches").tag(String?.none)
                        ForEach(snapshot.branches, id: \.self) { Text($0).tag(Optional($0)) }
                    }
                }
                if sources.count > 1 {
                    Picker("Source", selection: $viewModel.trendSource) {
                        Text("All sources").tag(TimingBasis?.none)
                        ForEach(sources.sorted { $0.rawValue < $1.rawValue }, id: \.self) {
                            Text($0.rawValue).tag(Optional($0))
                        }
                    }
                }
            }.pickerStyle(.menu)
            if viewModel.trendRange.preset == .custom {
                DatePicker("From", selection: $viewModel.trendRange.customStart)
                DatePicker("To", selection: $viewModel.trendRange.customEnd)
            }
        }
    }

    private func overview(_ snapshot: TrendSnapshot, _ dashboard: TrendDashboard) -> some View {
        let stats = snapshot.stats
        return VStack(alignment: .leading, spacing: 8) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 105))], alignment: .leading, spacing: 10) {
                RunMetric("Runs", stats.count.formatted())
                RunMetric("Failed", stats.failed.formatted())
                if stats.unknown > 0 { RunMetric("Unknown", stats.unknown.formatted()) }
                RunMetric("Failure rate", stats.succeeded + stats.failed == 0 ? "—" : stats.failureRate.formatted(.percent.precision(.fractionLength(1))))
                RunMetric("Included", dashboard.included.formatted())
                RunMetric("Total included time", dashboard.included == 0 ? "—" : DurationFormat.display(dashboard.cumulativeTime))
            }
            if dashboard.profiles {
                Text("Profile measurements only · Excludes known failures. Unknown outcomes may include failed builds.")
                    .foregroundStyle(.orange)
            } else if let anchor = dashboard.anchor {
                Text("\(anchor.context.basis.rawValue) · Matching successes on \(anchor.gitBranch ?? "unknown branch") · \(stats.count - dashboard.included) excluded. Failure rate uses all known outcomes.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let delta = stats.latestVsMedian {
                Text("Latest run \(DurationFormat.signed(delta)) vs the median of \(min(20, stats.included - 1)) previous matches.")
                    .font(.callout)
            }
        }
    }

    private func chart(_ series: MetricSeries, snapshot: TrendSnapshot, dashboard: TrendDashboard, scroll: ScrollViewProxy) -> some View {
        let bucket = selectedBucket(series)
        return RunPanel {
            HStack {
                Picker("Metric", selection: $viewModel.trendMetric) {
                    ForEach(dashboard.series) { Text($0.metric.rawValue).tag($0.metric) }
                }.frame(maxWidth: 310)
                Spacer()
                if !dashboard.tasks.isEmpty {
                    Menu {
                        ForEach(dashboard.tasks, id: \.self) { path in
                            Button(path) {
                                viewModel.trendTask = path
                                viewModel.trendMetric = .individual
                            }
                        }
                    } label: { Label("Inspect task", systemImage: "checklist") }
                    .fixedSize()
                }
            }
            if series.metric == .individual, let task = viewModel.trendTask {
                Text(task).font(.headline.monospaced()).textSelection(.enabled)
            }
            Text(series.metric.explanation).foregroundStyle(.secondary).font(.callout)
            PercentileLineChart(series: series, selection: $viewModel.trendSelection, resolution: viewModel.trendResolution,
                                runs: snapshot.runs, inspect: { id in Task { await viewModel.openTrendRun(id) } })
            HStack {
                if let bucket {
                    Text(bucket.interval.start.formatted(date: .abbreviated, time: .shortened))
                    Button("Show runs") { scroll.scrollTo("runs", anchor: .top) }.buttonStyle(.link)
                    Button("Clear") { viewModel.trendSelection = nil }.buttonStyle(.link)
                } else {
                    Text(series.buckets.count == 1 ? "Select a point to open the run." : "Select a point to inspect its runs.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text("n = \((bucket?.values ?? series.summary).count.formatted())").monospacedDigit()
            }.font(.callout)
            if let smallest = series.buckets.map(\.values.count).min(), smallest < 100 {
                Text("Some intervals have fewer than 100 samples. P99 can be close to the maximum. Below 10, P90 is also sensitive to individual runs.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func breakdown(_ dashboard: TrendDashboard, current: MetricSeries, scroll: ScrollViewProxy) -> some View {
        RunPanel {
            Text("Percentiles across the full range").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 9) {
                GridRow {
                    Text("Metric").frame(maxWidth: .infinity, alignment: .leading)
                    Text("Samples")
                    Text("P50").foregroundStyle(.blue)
                    Text("P90").foregroundStyle(.purple)
                    Text("P99").foregroundStyle(.orange)
                }.font(.caption.bold())
                ForEach(dashboard.series) { row in
                    Divider()
                    GridRow {
                        Button {
                            viewModel.trendMetric = row.metric
                            viewModel.trendSelection = nil
                            scroll.scrollTo("top", anchor: .top)
                        } label: {
                            HStack {
                                Image(systemName: row.id == current.id ? "chart.xyaxis.line" : "chevron.right")
                                    .frame(width: 16)
                                Text(row.metric.rawValue)
                            }
                        }.buttonStyle(.link).help(row.metric.explanation)
                        Text(row.summary.count.formatted()).gridColumnAlignment(.trailing)
                        Text(row.metric.display(row.summary.p50)).gridColumnAlignment(.trailing)
                        Text(row.metric.display(row.summary.p90)).gridColumnAlignment(.trailing)
                        Text(row.metric.display(row.summary.p99)).gridColumnAlignment(.trailing)
                    }.fontWeight(row.id == current.id ? .semibold : .regular)
                }
            }.monospacedDigit()
            Text("P50 is the median. P90 and P99 mark the upper 10% and 1%. Calculated from individual samples with linear interpolation. A run without the measurement is omitted.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func cacheAndReuse(_ summary: CacheTrendSummary) -> some View {
        RunPanel {
            VStack(alignment: .leading, spacing: 4) {
                Text("Cache & reuse trends").font(.headline)
                Text("Task reuse and build cache hit rate are reported separately.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 14)], alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Task reuse").font(.caption).foregroundStyle(.secondary)
                    if let reuse = summary.reuseRatePercent {
                        Text("\(formatPercent(reuse.p50)) median")
                            .font(.title3.monospacedDigit().weight(.medium))
                        Text("P90 \(formatPercent(reuse.p90)) · P99 \(formatPercent(reuse.p99))")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    } else {
                        Text("—").font(.title3.weight(.medium)).foregroundStyle(.secondary)
                    }
                    Text("\(summary.reuseSampleCount.formatted()) of \(summary.totalRuns.formatted()) runs (\(formatCoverage(summary.reuseCoverage)))")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Text("Up-to-date plus from-cache tasks as a share of executed, up-to-date and from-cache tasks.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(.background.tertiary, in: RoundedRectangle(cornerRadius: 8))
                .accessibilityElement(children: .combine)

                VStack(alignment: .leading, spacing: 6) {
                    Text("Cache hit rate").font(.caption).foregroundStyle(.secondary)
                    if let hitRate = summary.hitRatePercent {
                        let lookups = summary.observedHitCount + summary.observedMissCount
                        Text("\(formatPercent(hitRate.p50)) median")
                            .font(.title3.monospacedDigit().weight(.medium))
                        Text("P90 \(formatPercent(hitRate.p90)) · P99 \(formatPercent(hitRate.p99))")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        Text("\(summary.observedHitCount.formatted()) hits / \(lookups.formatted()) observed lookups")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        Text("\(summary.hitRateSampleCount.formatted()) of \(summary.totalRuns.formatted()) runs (\(formatCoverage(summary.hitRateCoverage)))")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    } else {
                        Text("Unavailable").font(.title3.weight(.medium)).foregroundStyle(.secondary)
                        Text("\(summary.hitRateSampleCount.formatted()) of \(summary.totalRuns.formatted()) runs (\(formatCoverage(summary.hitRateCoverage)))")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        Text(summary.hitRateUnavailableReason ?? "Cache misses are not observed in these runs.")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(.background.tertiary, in: RoundedRectangle(cornerRadius: 8))
                .accessibilityElement(children: .combine)
            }

            if let saving = summary.estimatedWorkSaving {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text("Estimated task work saved").font(.subheadline.weight(.semibold))
                        Text("Estimate")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(.orange.opacity(0.15), in: Capsule())
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 10)], alignment: .leading, spacing: 10) {
                        RunMetric("Total work saved", DurationFormat.display(saving.totalWorkSaved))
                        RunMetric("Median per run", DurationFormat.display(saving.perRunMedianWorkSaved))
                        RunMetric("Comparable tasks", saving.comparableTaskCount.formatted())
                        if saving.unmatchedRestoredTaskCount > 0 {
                            RunMetric("Excluded restored", saving.unmatchedRestoredTaskCount.formatted())
                        }
                    }
                    Label(saving.uncertaintyLabel, systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func formatPercent(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...1))) + "%"
    }

    private func formatCoverage(_ value: Double) -> String {
        value.formatted(.percent.precision(.fractionLength(0)))
    }

    private func volume(_ dashboard: TrendDashboard) -> some View {
        RunPanel {
            Text("Build volume and outcomes").font(.headline)
            Text("All recorded outcomes in the selection, including runs excluded from performance metrics.")
                .font(.callout).foregroundStyle(.secondary)
            Chart {
                ForEach(dashboard.volume) { bucket in
                    ForEach(BuildOutcome.allCases) { outcome in
                        if let count = bucket.outcomes[outcome] {
                            BarMark(
                                x: .value("Period", bucket.id, unit: viewModel.trendResolution.component),
                                y: .value("Runs", count),
                                stacking: .standard
                            )
                            .foregroundStyle(by: .value("Outcome", outcome.displayName))
                        }
                    }
                }
            }
            .chartForegroundStyleScale(["Succeeded": Color.teal, "Failed": Color.red, "Unknown": Color.gray])
            .chartYAxisLabel("Runs").frame(height: 145)
        }
    }

    private func selectedBucket(_ series: MetricSeries) -> TrendBucket? {
        guard let selected = viewModel.trendSelection else { return nil }
        return series.buckets.first { $0.id == selected }
    }

    private func runs(_ snapshot: TrendSnapshot, dashboard: TrendDashboard) -> some View {
        let series = dashboard.series.first { $0.metric == viewModel.trendMetric }
        let interval = series.flatMap(selectedBucket)?.interval
        let values = series?.samples ?? [:]
        var rows = snapshot.runs.reversed().filter { run in
            guard let interval else { return true }
            return run.startedAt >= interval.start && run.startedAt < interval.end && values[run.id] != nil
        }
        if slowestFirst { rows.sort { values[$0.id, default: -1] > values[$1.id, default: -1] } }
        return RunPanel {
            HStack {
                Text("Runs · \(rows.count.formatted())").font(.headline)
                if interval != nil {
                    Button("Clear interval") { viewModel.trendSelection = nil }.buttonStyle(.link)
                }
                Spacer()
                Picker("Order", selection: $slowestFirst) {
                    Text("Newest").tag(false)
                    Text("Highest value").tag(true)
                }.fixedSize().labelsHidden()
            }
            if let metric = series?.metric { Text(metric.rawValue).font(.caption).foregroundStyle(.secondary) }
            ForEach(rows.prefix(page * 40)) { run in
                Button {
                    Task { await viewModel.openTrendRun(run.id) }
                } label: {
                    HStack {
                        StatusBadge(outcome: run.outcome)
                        Text(run.startedAt.runTimestamp).font(.callout.monospacedDigit())
                        if let branch = run.gitBranch { Text(branch).lineLimit(1).foregroundStyle(.secondary) }
                        Spacer()
                        if let value = values[run.id], let metric = series?.metric {
                            Text(metric.display(value)).monospacedDigit()
                        } else {
                            Text("Excluded · \(run.durationLabel)").foregroundStyle(.secondary)
                        }
                        Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            if rows.count > page * 40 { Button("Show more runs") { page += 1 } }
        }
    }
}

struct DurationSparkline: View {
    let durations: [TimeInterval]

    var body: some View {
        Chart(Array(durations.enumerated()), id: \.offset) { item in
            LineMark(
                x: .value("i", item.offset),
                y: .value("d", item.element)
            )
            .foregroundStyle(Color.accentColor)
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartLegend(.hidden)
        .frame(width: 56, height: 18)
        .accessibilityHidden(true)
    }
}
