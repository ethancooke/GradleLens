import GradleLensCore
import SwiftUI

struct BuildListView: View {
    @Bindable var viewModel: AppViewModel

    var body: some View {
        let rows = viewModel.filteredBuilds
        VStack(spacing: 0) {
            HStack {
                TextField("Command, branch, failed task", text: $viewModel.searchText)
                    .textFieldStyle(.roundedBorder)
                Picker("Outcome", selection: $viewModel.outcomeFilter) {
                    Text("All").tag(Optional<BuildOutcome>.none)
                    ForEach(BuildOutcome.allCases) { item in
                        Text(item.displayName).tag(Optional(item))
                    }
                }
                .labelsHidden().frame(width: 94)
            }.padding(10)
            if viewModel.compareBaselineID != nil && viewModel.comparison == nil {
                HStack {
                    Text("A pinned · choose B").font(.callout)
                    Spacer()
                    Button("Cancel") { viewModel.clearComparison() }
                }.padding(10)
            }
            if rows.isEmpty {
                if !viewModel.builds.isEmpty {
                    EmptyStateView(systemImage: "line.3.horizontal.decrease", title: "No matching runs",
                                   message: "Try a different command or outcome.", actionTitle: "Clear filters") {
                        viewModel.searchText = ""
                        viewModel.outcomeFilter = nil
                    }
                } else {
                    Spacer()
                }
            } else {
                List(selection: Binding<UUID?>(
                    get: { viewModel.section == .runs ? viewModel.selectedBuildID : nil },
                    set: { id in
                        guard let id else { return }
                        Task {
                            viewModel.showSection(.runs)
                            if viewModel.comparison != nil { viewModel.clearComparison() }
                            await viewModel.selectBuild(id)
                            if viewModel.compareBaselineID != nil { await viewModel.markForCompare(id) }
                        }
                    }
                )) {
                    ForEach(rows) { build in
                        BuildRow(build: build, role: viewModel.compareBaselineID == build.id ? "A" :
                                    viewModel.compareCandidateID == build.id ? "B" : nil)
                            .tag(build.id)
                            .contextMenu {
                                Button("Pin as baseline A") {
                                    viewModel.showSection(.runs)
                                    viewModel.clearComparison()
                                    Task { await viewModel.markForCompare(build.id) }
                                }
                                if viewModel.compareBaselineID != nil && viewModel.compareBaselineID != build.id {
                                    Button("Compare as B") { Task { await viewModel.markForCompare(build.id) } }
                                }
                                Button("Trends for this command") { viewModel.showTrends(for: build.commandKey) }
                            }
                    }
                }
                .listStyle(.sidebar)
            }
            HStack {
                Text("\(rows.count) of \(viewModel.builds.count) runs")
                Spacer()
                if viewModel.isIndexing { ProgressView().controlSize(.small) }
                Button("Capture a run") { viewModel.showCaptureOnboarding = true }
                    .buttonStyle(.link)
            }
            .font(.callout).padding(12)
        }
        .navigationTitle("GradleLens")
    }
}

private struct BuildRow: View {
    let build: BuildRecord
    let role: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if let role { Text(role).bold().foregroundStyle(.tint) }
                Text(build.commandKey).font(.headline).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(build.durationLabel).monospacedDigit().fixedSize()
            }
            HStack {
                StatusBadge(outcome: build.outcome)
                Spacer()
                Text(build.startedAt.runTimestamp)
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            HStack {
                Text(build.context.basis.rawValue)
                if let branch = build.gitBranch { Text("· \(branch)").lineLimit(1) }
                if build.context.partial { Text("Partial") }
            }.foregroundStyle(.secondary)
            if build.outcome == .failed {
                Text(build.context.failedTasks.first ?? (build.context.scriptFailed == true
                    ? "Build script failed" : build.context.failure ?? "No failing task recorded"))
                    .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
            }
        }.font(.caption).padding(.vertical, 6)
    }
}
