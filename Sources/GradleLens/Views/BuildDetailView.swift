import GradleLensCore
import SwiftUI

struct BuildDetailView: View {
    @Bindable var viewModel: AppViewModel
    @State private var inspected: ProfileTask?
    @State private var result: TaskResult?
    @State private var supplement: SupportingEvidence?
    @State private var showSupplement = false

    var body: some View {
        Group {
            if let detail = viewModel.selectedDetail {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        if viewModel.returningToTrend {
                            Button("Back to Trends") { viewModel.showTrends() }.buttonStyle(.link)
                        }
                        header(detail.record)
                        evidence(detail.record)
                        if detail.record.eligible {
                            RunDiagnosis(viewModel: viewModel, record: detail.record)
                        }
                        if let change = viewModel.recentChange, change.canCompareDuration, change.hasTaskEvidence {
                            highlights(change)
                        }
                        if let accounting = ElapsedAccounting.analyze(detail: detail) {
                            ElapsedAccountingView(accounting: accounting)
                        }
                        if detail.record.context.reportSource?.isCurrentCapture == true {
                            ConfigurationCacheView(diagnosis: ConfigurationCacheDiagnosis.from(record: detail.record))
                        }
                        if let report = detail.report {
                            if !report.tasks.isEmpty {
                                summary(report)
                                RunPanel { TimelineView(tasks: report.tasks) { inspected = $0 } }
                                if report.hasStartOffsets {
                                    ParallelismView(
                                        profile: ConcurrencyProfile(
                                            tasks: report.tasks,
                                            graph: ParallelismAnalysis.incompleteGraph(from: report.trace, tasks: report.tasks)
                                        )
                                    )
                                }
                                taskList(report)
                            }
                            if let testExecutions = report.testExecutions, !testExecutions.isEmpty {
                                TestExplorerView(
                                    attempts: testExecutions,
                                    onSelectRun: { runID in
                                        Task { await viewModel.selectBuild(runID) }
                                    }
                                )
                            }
                            if let dependencyGraphs = report.dependencyGraphs {
                                DependencyExplorerView(
                                    graphs: dependencyGraphs,
                                    coverage: detail.record.context.effectiveCoverage.dependencies
                                )
                            }
                            if !report.dependencyResolution.isEmpty {
                                ResolutionProfileView(
                                    profile: ResolutionProfileParser.from(profileReport: report)
                                )
                            }
                            if !report.configuration.isEmpty {
                                ConfigurationAttributionView(
                                    report: ConfigurationAttributionParser.fromProfileReport(report)
                                )
                            }
                            if !report.summary.phases.isEmpty {
                                RunPanel {
                                    Text("Profile measurements").font(.headline)
                                    PhaseBreakdownView(summary: report.summary)
                                    breakdown("Configuration", report.configuration)
                                    breakdown("Dependency resolution", report.dependencyResolution)
                                    breakdown("Artifact transforms", report.artifactTransforms)
                                }
                            }
                        } else {
                            Text("Only summary metadata remains. Task and phase comparisons are unavailable.")
                        }
                        sources(detail.record)
                    }.padding(24)
                }
                .sheet(isPresented: $showSupplement, onDismiss: { supplement = nil }) {
                    if let supplement { SupportingEvidenceView(evidence: supplement) }
                }
                .sheet(item: $inspected) { task in
                    TaskInspectorSheet(viewModel: viewModel, task: task, record: detail.record)
                }
            } else if viewModel.isIndexing || viewModel.isLoading {
                ProgressView("Reading local evidence…")
            } else if viewModel.selectedProject == nil {
                EmptyStateView(systemImage: "folder", title: "Open a Gradle project",
                               message: "Find recent IDE projects, watch a folder or choose a Gradle root.",
                               actionTitle: "Manage projects…") { viewModel.showProjectManager = true }
            } else if viewModel.builds.isEmpty {
                EmptyStateView(systemImage: "terminal", title: "Capture your first run",
                               message: "GradleLens reads recorded task events and existing HTML profiles. Ordinary builds may leave neither.",
                               actionTitle: "Show capture instructions") { viewModel.showCaptureOnboarding = true }
            } else {
                EmptyStateView(systemImage: "clock", title: "Select a run", message: "Choose a run to inspect its evidence.")
            }
        }.navigationTitle(viewModel.selectedProject?.name ?? "GradleLens")
    }

    private func header(_ row: BuildRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                StatusBadge(outcome: row.outcome)
                Text(row.startedAt.runTimestamp).foregroundStyle(.secondary)
                Spacer()
                Menu {
                    Button("Pin as baseline A") {
                        viewModel.clearComparison()
                        Task { await viewModel.markForCompare(row.id) }
                    }
                    Button("Trends for this command") { viewModel.showTrends() }
                } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize()
            }
            Text(row.commandKey).font(.title.weight(.semibold)).textSelection(.enabled)
            HStack(alignment: .firstTextBaseline) {
                Text(row.durationLabel).font(.system(size: 32, weight: .semibold, design: .rounded)).fixedSize()
                Text(row.context.basis.rawValue).foregroundStyle(.secondary)
            }
            if let previous = viewModel.recentChange?.baseline {
                let delta = row.duration - previous.duration
                let title = row.eligible ? "Compare with previous match" : "Compare with last success"
                Button(title) { Task { await viewModel.compareWithPrevious() } }
                    .buttonStyle(.borderedProminent)
                if row.eligible {
                    Text("\(DurationFormat.signed(delta)) vs \(previous.startedAt.runTimestamp) · same command and recorded settings")
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("No earlier matching success. Pin a run as A to compare manually.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func highlights(_ change: BuildComparison) -> some View {
        let changed = change.sharedTaskDeltas.filter { $0.baselineResult != $0.candidateResult }
        let count = changed.count + change.appeared.count + change.disappeared.count
        if count > 0 {
            RunPanel {
                Label("What changed since the previous match", systemImage: "arrow.left.arrow.right").font(.headline)
                ForEach(changed.prefix(3)) { task in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(task.path).font(.body.monospaced()).textSelection(.enabled)
                        Text("\(task.baselineResult?.displayName ?? "—") → \(task.candidateResult?.displayName ?? "—")  ·  \(DurationFormat.signed(task.durationDelta ?? 0))")
                        if let reason = task.reasons.first { Text(reason).foregroundStyle(.secondary) }
                    }
                }
                if count > 3 || !change.appeared.isEmpty || !change.disappeared.isEmpty {
                    Text("\(changed.count) changed state · \(change.appeared.count) new · \(change.disappeared.count) no longer observed")
                }
            }
        }
    }

    @ViewBuilder private func evidence(_ row: BuildRecord) -> some View {
        let context = row.context
        if row.outcome == .failed {
            RunPanel {
                Label(failureTitle(row), systemImage: "exclamationmark.octagon.fill")
                    .font(.headline).foregroundStyle(.red)
                ForEach(context.failedTasks, id: \.self) { path in
                    Button(path) { viewModel.taskSearch = path; inspected = viewModel.selectedDetail?.report?.tasks.first { $0.path == path } }
                        .buttonStyle(.link).font(.body.monospaced())
                }
                if let failure = context.failure { Text(failure).textSelection(.enabled) }
                Text("Review the original build output for the error message. GradleLens omits raw logs and exception text.")
                    .foregroundStyle(.secondary)
                supplementButton
            }
        }
        if row.outcome == .unknown || context.basis == .legacy || context.partial || context.reportSource == .automatic {
            RunPanel {
                Label("Evidence limits", systemImage: "info.circle").font(.headline)
                if context.partial { Text("Incomplete or conflicting evidence. Automatic comparisons are disabled.") }
                if context.basis == .legacy { Text("Legacy capture can include stale timing. Excluded from performance baselines.") }
                if row.outcome == .unknown { Text("No reliable final result was recorded. A blank profile result cannot establish success.") }
                if context.reportSource == .automatic { Text("Outcome describes Gradle work. Client exit and end-to-end elapsed time are unavailable.") }
            }
        }
    }

    private var supplementButton: some View {
        Button("Inspect log or JUnit XML…") {
            openSupplement()
        }
    }

    private func openSupplement() {
        let panel = NSOpenPanel()
        panel.message = "Read one local log or XML file (up to 4 MB). Task, suite, class and test names may appear on screen. Nothing is saved."
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task {
                do {
                    supplement = try await SupportingEvidenceReader().read(url)
                    showSupplement = true
                } catch { viewModel.errorMessage = error.localizedDescription }
            }
        }
    }

    private func failureTitle(_ row: BuildRecord) -> String {
        if !row.context.failedTasks.isEmpty { return "Task failure" }
        if row.context.scriptFailed == true { return "Build script failed" }
        if row.context.failure == "TaskSelectionException" { return "Gradle could not select a task" }
        if row.context.workOutcome == .succeeded { return "Client failed after Gradle work completed" }
        return "Build failed without a recorded failing task"
    }

    private func summary(_ report: ProfileReport) -> some View {
        let counts = report.taskCountsByResult
        let eligibility = CacheEligibilitySummary(tasks: report.tasks)
        return RunPanel {
            Text("Task outcomes · \(report.tasks.count)").font(.headline)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 94))], alignment: .leading, spacing: 12) {
                ForEach(TaskResult.allCases.filter { counts[$0] != nil }) { type in
                    RunMetric(type.displayName, "\(counts[type, default: 0])")
                }
            }
            Divider()
            HStack(alignment: .firstTextBaseline) {
                Text("Cache eligibility").font(.subheadline.weight(.semibold))
                Spacer()
                Text("Hits (FROM-CACHE): \(eligibility.observedCacheHits)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 108))], alignment: .leading, spacing: 12) {
                if eligibility.cacheable > 0 {
                    RunMetric(CacheEligibility.cacheable.displayName, "\(eligibility.cacheable)")
                }
                if eligibility.disabled > 0 {
                    RunMetric(CacheEligibility.disabled.displayName, "\(eligibility.disabled)")
                }
                if eligibility.ineligible > 0 {
                    RunMetric(CacheEligibility.ineligible.displayName, "\(eligibility.ineligible)")
                }
                if eligibility.unknown > 0 {
                    RunMetric(CacheEligibility.unknown.displayName, "\(eligibility.unknown)")
                }
            }
            Text("UP-TO-DATE reuses existing outputs and never counts as a cache hit. Execution alone does not prove a cache miss.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func taskList(_ report: ProfileReport) -> some View {
        let query = viewModel.taskSearch
        let rows = report.tasksByDuration.filter {
            (result == nil || $0.result == result) && (query.isEmpty
                || $0.path.localizedCaseInsensitiveContains(query)
                || $0.reasons.joined().localizedCaseInsensitiveContains(query)
                || ($0.cacheEligibility?.displayName.localizedCaseInsensitiveContains(query) ?? false)
                || ($0.cacheEligibilityReason?.localizedCaseInsensitiveContains(query) ?? false))
        }
        return RunPanel {
            Text("Tasks · \(rows.count)").font(.headline)
            HStack {
                TextField("Filter by task, reason, or cache eligibility", text: $viewModel.taskSearch).textFieldStyle(.roundedBorder)
                Picker("Result", selection: $result) {
                    Text("All outcomes").tag(TaskResult?.none)
                    ForEach(TaskResult.allCases) { type in Text(type.displayName).tag(Optional(type)) }
                }.labelsHidden().fixedSize()
            }
            LazyVStack(spacing: 10) {
                ForEach(rows) { task in
                    let effectiveEligibility: CacheEligibility = task.result == .fromCache
                        ? .cacheable
                        : (task.cacheEligibility ?? .unknown)
                    Button { inspected = task } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(task.path).font(.body.monospaced()).lineLimit(1).truncationMode(.middle)
                                if let reason = task.reasons.first {
                                    Text(reason).font(.caption).foregroundStyle(.secondary)
                                }
                                if let cacheReason = task.cacheEligibilityReason, cacheReason != task.reasons.first {
                                    Text("Cache: \(cacheReason)").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Text(DurationFormat.display(task.duration)).monospacedDigit().fixedSize()
                            if task.cacheEligibility != nil || task.result == .fromCache {
                                CacheEligibilityBadge(eligibility: effectiveEligibility).fixedSize()
                            }
                            TaskResultBadge(result: task.result).fixedSize()
                            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).help(task.path)
                }
            }
        }
    }

    private func sources(_ row: BuildRecord) -> some View {
        let coverage = RunCoverageSummary(record: row)
        return RunPanel {
            Text("Run evidence").font(.headline)
            if row.outcome != .failed && coverage.recoveryAction?.kind != .inspectOutput {
                supplementButton
            }
            if row.context.reportSource?.hasRunIdentity == true {
                LabeledContent("Run ID", value: row.id.uuidString.lowercased()).font(.caption.monospaced())
            }
            LabeledContent("Report source", value: coverage.sourceLabel)
            LabeledContent("Timing source", value: coverage.timingSourceLabel)
            if row.context.reportSource?.isCurrentCapture == true || row.context.collectorVersion != nil {
                LabeledContent("Collector version", value: coverage.collectorVersionLabel)
            }
            LabeledContent("Gradle", value: row.gradleVersion ?? "Unknown")
            if let jdk = row.context.jdk { LabeledContent("JDK", value: jdk) }
            if let workers = row.context.workers { LabeledContent("Worker limit", value: String(workers)) }
            if let exit = row.context.exitCode { LabeledContent("Client exit code", value: String(exit)) }
            if let trace = viewModel.selectedDetail?.report?.trace {
                LabeledContent("Script fingerprints", value: trace.scripts.count.formatted())
                LabeledContent("Recorded project options", value: trace.properties.isEmpty ? "None" :
                    trace.properties.map { "-P" + $0 }.joined(separator: ", "))
                Text("Only filtered command-line names are recorded. Property values and script contents are omitted.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            DisclosureGroup("Capture coverage · \(coverage.compactSummary)") {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(coverage.items) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(item.domain.rawValue)
                                    .font(.callout.weight(.medium))
                                Spacer()
                                EvidenceStateBadge(state: item.state)
                            }
                            Text(item.note)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("\(item.domain.rawValue): \(item.state.rawValue). \(item.note)")
                    }
                }
                .padding(.top, 6)
            }
            if let action = coverage.recoveryAction, !(row.outcome == .failed && action.kind == .inspectOutput) {
                Divider()
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(action.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if !(viewModel.reviewMode && action.kind == .openSettings) {
                        recoveryActionView(action)
                            .fixedSize()
                    }
                }
            }
            if !row.context.directory.isEmpty { LabeledContent("Working directory", value: row.context.directory) }
            if let branch = row.gitBranch { LabeledContent("Branch at capture", value: branch) }
            if let commit = row.gitCommit { LabeledContent("Commit", value: String(commit.prefix(12))) }
            if !row.context.flags.isEmpty { LabeledContent("Recorded options", value: row.context.flags.joined(separator: ", ")) }
            if row.context.reportSource?.isCurrentCapture == true {
                Text("Only recorded options are compared. Project properties, implicit defaults, machine load and daemon warmth may differ. The configuration cache flag shows activation. Inspect the console log to check reuse.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let file = row.scanURL ?? row.profileURL {
                if FileManager.default.fileExists(atPath: file.path) {
                    Button("Reveal source in Finder") { WorkspaceOpener.reveal(file) }
                } else { Text("Source removed · showing stored evidence").foregroundStyle(.secondary) }
            }
        }.textSelection(.enabled)
    }

    @ViewBuilder private func recoveryActionView(_ action: RecoveryAction) -> some View {
        switch action.kind {
        case .openSettings:
            if !viewModel.reviewMode {
                SettingsLink { Text(action.title) }.buttonStyle(.link)
            }
        case .manageProjects:
            Button(action.title) { viewModel.showProjectManager = true }.buttonStyle(.link)
        case .captureRun:
            Button(action.title) { viewModel.showCaptureOnboarding = true }.buttonStyle(.link)
        case .inspectOutput:
            Button(action.title) { openSupplement() }.buttonStyle(.link)
        }
    }

    @ViewBuilder private func breakdown(_ name: String, _ values: [NamedDuration]) -> some View {
        if !values.isEmpty {
            DisclosureGroup(name) {
                ForEach(Array(values.enumerated()), id: \.offset) { _, item in
                    LabeledContent(item.name, value: DurationFormat.display(item.duration))
                }
            }
        }
    }
}

private struct TaskInspectorSheet: View {
    let viewModel: AppViewModel
    let task: ProfileTask
    let record: BuildRecord

    private var effectiveEligibility: CacheEligibility {
        task.result == .fromCache ? .cacheable : (task.cacheEligibility ?? .unknown)
    }

    private var eligibilityNote: String {
        switch task.result {
        case .fromCache:
            "Restored from a build cache entry. Cache location is not reported by task events."
        case .upToDate:
            "Existing outputs were reused locally. UP-TO-DATE never counts as a build cache hit."
        case .executed:
            "Execution alone does not prove a build cache miss without cache lookup evidence."
        default:
            "Cache eligibility reflects only categorized evidence exposed by Gradle's public task events."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TaskInspector(viewModel: viewModel, task: task, record: record)
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Cache eligibility")
                        .font(.subheadline.weight(.semibold))
                    CacheEligibilityBadge(eligibility: effectiveEligibility)
                    if let reason = task.cacheEligibilityReason {
                        Text(reason)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                Text(eligibilityNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(
                "Cache eligibility: \(effectiveEligibility.displayName). "
                + (task.cacheEligibilityReason.map { "\($0). " } ?? "")
                + eligibilityNote
            )
        }
        .frame(width: 580)
    }
}

private struct CacheEligibilityBadge: View {
    let eligibility: CacheEligibility

    var body: some View {
        Text(eligibility.displayName)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
            .foregroundStyle(color)
            .accessibilityLabel("Cache eligibility: \(eligibility.displayName)")
    }

    private var color: Color {
        switch eligibility {
        case .cacheable: .teal
        case .disabled: .orange
        case .ineligible: .purple
        case .unknown: .secondary
        }
    }
}

private struct RunDiagnosis: View {
    let viewModel: AppViewModel
    let record: BuildRecord
    @State private var insights: BuildInsights?
    @State private var issue: String?

    var body: some View {
        VStack(alignment: .leading) {
            if let insights {
                BuildInsightsView(insights: insights, viewModel: viewModel, overview: false)
            } else if let issue { Text(issue).foregroundStyle(.red) }
            else { ProgressView().controlSize(.small) }
        }
        .task(id: viewModel.builds) {
            issue = nil
            do {
                let result = try await viewModel.insights(for: record)
                if !Task.isCancelled { insights = result }
            } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }
}
