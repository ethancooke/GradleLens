import GradleLensCore
import SwiftUI

private struct OverviewRequest: Equatable {
    let project: String?
    let rows: [BuildRecord]
    let range: TrendRange
    let command: String?
}

struct ProjectOverviewView: View {
    @Bindable var viewModel: AppViewModel
    @State private var data: (ProjectOverview, BuildInsights?)?
    @State private var error: String?
    @State private var selectedDay: Date?

    var body: some View {
        let request = OverviewRequest(project: viewModel.selectedProjectID, rows: viewModel.builds,
                                      range: viewModel.overviewRange, command: viewModel.overviewCommand)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("Project overview").font(.title.bold())
                    Spacer()
                    Picker("Period", selection: $viewModel.overviewRange.preset) {
                        ForEach([TrendPreset.week, .month, .quarter, .all]) { Text($0.displayName).tag($0) }
                    }.labelsHidden().fixedSize()
                }
                if !viewModel.isSample { health }
                if let error { Text(error).foregroundStyle(.red) }
                else if let (overview, insights) = data {
                    if overview.runs.isEmpty {
                        empty
                    } else {
                        metrics(overview)
                        if let latest = overview.runs.first, latest.outcome == .failed {
                            Button {
                                Task { await viewModel.inspectRun(latest.id) }
                            } label: {
                                Label("Latest run failed · \(latest.context.failedTasks.first ?? latest.commandKey)",
                                      systemImage: "exclamationmark.octagon.fill")
                            }.buttonStyle(.link).foregroundStyle(.red)
                        }
                        if overview.slowCommands.contains(where: { $0.run.commandKey != overview.focus }) {
                            Menu {
                                ForEach(overview.slowCommands, id: \.run.id) { entry in
                                    Button("\(entry.run.commandKey) · \(entry.run.durationLabel)") {
                                        viewModel.overviewCommand = entry.run.commandKey
                                    }
                                }
                            } label: {
                                Label("Slow commands · \(overview.slowCommands.count)", systemImage: "exclamationmark.triangle")
                            }.fixedSize()
                        }
                        if let command = overview.focus {
                            commandPicker(overview, command: command)
                            if let insights {
                                BuildInsightsView(insights: insights, viewModel: viewModel, overview: true)
                                    .id(insights.run.id)
                            }
                            if let series = overview.series {
                                chart(overview, series: series, command: command)
                            } else {
                                Text("No complete, comparable successes for this command. Try another command or check the source in Trends.")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if !overview.failures.isEmpty { recurring(overview.failures) }
                        if !overview.commands.isEmpty { expensive(overview) }
                        recent(overview)
                    }
                } else { ProgressView().frame(maxWidth: .infinity) }
            }.padding(20)
        }
        .navigationTitle(viewModel.selectedProject?.name ?? "GradleLens")
        .task(id: request) {
            selectedDay = nil
            data = nil
            error = nil
            do {
                let result = try await viewModel.overview()
                if !Task.isCancelled { data = result }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }

    private var health: some View {
        let status = viewModel.health
        return Button {
            viewModel.refreshCaptureStatus()
            viewModel.showingHealth = true
        } label: {
            HStack {
                Image(systemName: status.needsAttention ? "exclamationmark.triangle.fill" : "waveform.path.ecg")
                    .foregroundStyle(status.needsAttention ? Color.orange : Color.accentColor)
                Text("Capture health").fontWeight(.medium)
                Text(status.state.rawValue).foregroundStyle(.secondary)
                Spacer()
                if let run = status.latest {
                    Text("Last capture \(run.startedAt, style: .relative) ago").font(.callout).foregroundStyle(.secondary)
                }
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
            }.padding(12).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
        }.buttonStyle(.plain)
    }

    @ViewBuilder private var empty: some View {
        if viewModel.builds.isEmpty {
            EmptyStateView(systemImage: "terminal", title: "Capture your first run",
                           message: "Run a build from your terminal or import a Gradle profile.",
                           actionTitle: "Capture a run") { viewModel.showCaptureOnboarding = true }
        } else {
            EmptyStateView(systemImage: "calendar", title: "No runs in this period",
                           message: "Earlier reports are still in your history.",
                           actionTitle: "Show all history") { viewModel.overviewRange.preset = .all }
        }
    }

    private func metrics(_ overview: ProjectOverview) -> some View {
        let known = overview.runs.count - overview.unknown
        let rate = known == 0 ? "—" : (Double(known - overview.failed) / Double(known)).formatted(.percent.precision(.fractionLength(0...1)))
        return VStack(alignment: .leading, spacing: 7) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 112))], alignment: .leading) {
                RunMetric("Reports", overview.runs.count.formatted())
                RunMetric("Success rate", rate)
                RunMetric("Failed", overview.failed.formatted())
                RunMetric("Client time", overview.clientCount > 0 ? DurationFormat.display(overview.elapsed) : "—")
            }
            Text("All commands · \(known) known outcomes · \(overview.clientCount) complete client timings. Multiple reports can describe one build.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func commandPicker(_ overview: ProjectOverview, command: String) -> some View {
        HStack {
            Picker("Command", selection: Binding(get: { command }, set: { viewModel.overviewCommand = $0 })) {
                ForEach(Set(overview.runs.map(\.commandKey)).union([command]).sorted(), id: \.self) { Text($0).tag($0) }
            }.frame(maxWidth: 370, alignment: .leading)
            Spacer()
            Button("Open Trends", systemImage: "chart.xyaxis.line") { viewModel.openOverviewTrends(command) }
        }
    }

    private func chart(_ overview: ProjectOverview, series: MetricSeries, command: String) -> some View {
        RunPanel {
            HStack {
                Text(series.metric.rawValue).font(.headline)
                if let branch = overview.matched.last?.gitBranch { Text(branch).foregroundStyle(.secondary) }
                Spacer()
                Text("\(series.summary.count) matching successes").font(.caption).foregroundStyle(.secondary)
            }
            PercentileLineChart(series: series, selection: $selectedDay, resolution: .day,
                                runs: overview.matched) { id in Task { await viewModel.inspectRun(id) } }
            if let day = selectedDay, let bucket = series.buckets.first(where: { $0.id == day }) {
                Button("Explore \(bucket.values.count) matches on \(day.formatted(date: .abbreviated, time: .omitted))") {
                    viewModel.openOverviewTrends(command, day: day)
                }.buttonStyle(.link)
            }
            if series.summary.count < 100 || selectedDay != nil {
                Text("Small samples can put P99 close to the slowest run.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func recurring(_ groups: [ProjectOverview.Failure]) -> some View {
        RunPanel {
            Label("Recurring task failures", systemImage: "exclamationmark.circle").font(.headline)
            ForEach(groups.prefix(5)) { failure in
                HStack {
                    VStack(alignment: .leading) {
                        Text(failure.task).font(.body.monospaced())
                        Text(failure.latest.commandKey).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text("\(failure.count) failures").foregroundStyle(.red)
                    Button("Inspect latest") { Task { await viewModel.inspectRun(failure.latest.id) } }
                }
            }
        }
    }

    private func expensive(_ overview: ProjectOverview) -> some View {
        RunPanel {
            Text("Most client time by command").font(.headline)
            ForEach(overview.commands.prefix(5)) { row in
                HStack {
                    Button(row.key) { viewModel.overviewCommand = row.key; viewModel.openOverviewTrends(row.key) }
                        .buttonStyle(.link).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text("\(row.count) runs").foregroundStyle(.secondary)
                    Text(DurationFormat.display(row.elapsed)).monospacedDigit()
                }
                ProgressView(value: row.elapsed, total: max(0.001, overview.elapsed))
                    .accessibilityLabel(row.key)
            }
        }
    }

    private func recent(_ overview: ProjectOverview) -> some View {
        RunPanel {
            Text("Recent runs").font(.headline)
            ForEach(overview.runs.prefix(5)) { row in
                Button {
                    Task { await viewModel.inspectRun(row.id) }
                } label: {
                    HStack {
                        StatusBadge(outcome: row.outcome)
                        Text(row.commandKey).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(row.startedAt.formatted()).font(.caption).foregroundStyle(.secondary)
                        Text(row.durationLabel).monospacedDigit().help(row.context.basis.rawValue)
                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
    }
}
