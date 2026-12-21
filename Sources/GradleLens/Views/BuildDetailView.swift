import GradleLensCore
import SwiftUI

struct BuildDetailView: View {
    @Bindable var viewModel: AppViewModel
    @State private var inspected: ProfileTask?
    @State private var supplement: SupportingEvidence?
    @State private var showSupplement = false
    private struct AnalysisRequest: Equatable {
        let runID: UUID
        let history: [BuildRecord]
    }

    @State private var loadedInsights: BuildInsights?
    private var insights: BuildInsights? {
        loadedInsights?.run.id == viewModel.selectedBuildID ? loadedInsights : nil
    }
    @State private var insightIssue: String?
    @State private var changesExpanded = false
    @State private var tasksExpanded = false
    @State private var testsExpanded = false
    @State private var dependenciesExpanded = false
    @State private var evidenceExpanded = false
    @State private var initializedRecordID: UUID?

    var body: some View {
        Group {
            if let detail = viewModel.selectedDetail {
                let diagnosis = RunDiagnosisSummary.build(
                    detail: detail,
                    comparison: viewModel.recentChange,
                    insight: insights
                )
                let coverage = RunCoverageSummary(record: detail.record)
                let testState = detail.report?.testExecutions.flatMap {
                    $0.isEmpty ? nil : TestExplorerState(
                        attempts: $0,
                        coverageState: detail.record.context.effectiveCoverage.tests
                    )
                }
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 16) {
                            if viewModel.returningToTrend {
                                Button("Back to Trends") { viewModel.showTrends() }
                                    .buttonStyle(.link)
                            }
                            header(detail.record)
                            diagnosisCard(detail: detail, summary: diagnosis, proxy: proxy)
                            if hasChangesOrTiming(detail: detail) {
                                SectionDisclosure(
                                    title: "Changes & timing breakdown",
                                    systemImage: "arrow.left.arrow.right",
                                    detail: changesDetailLabel(detail: detail),
                                    isExpanded: $changesExpanded
                                ) {
                                    if let insights {
                                        BuildInsightsView(insights: insights, viewModel: viewModel, overview: false)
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
                                }
                            }
                            if let report = detail.report, !report.tasks.isEmpty {
                                SectionDisclosure(
                                    title: "Tasks & timeline · \(report.tasks.count)",
                                    systemImage: "list.bullet.rectangle",
                                    detail: tasksDetailLabel,
                                    isExpanded: $tasksExpanded
                                ) {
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
                                .id("tasks-section")
                            }
                            if let testExecutions = detail.report?.testExecutions, !testExecutions.isEmpty, let testState {
                                SectionDisclosure(
                                    title: "Tests · \(testState.cases.count)",
                                    systemImage: "checkmark.diamond",
                                    detail: testsDetailLabel(testState),
                                    isExpanded: $testsExpanded
                                ) {
                                    TestExplorerView(
                                        attempts: testExecutions,
                                        coverageState: detail.record.context.effectiveCoverage.tests,
                                        onSelectRun: { runID in
                                            Task { await viewModel.selectBuild(runID) }
                                        }
                                    )
                                }
                                .id("tests-section")
                            }
                            if let report = detail.report, hasDependenciesOrProfile(report) {
                                SectionDisclosure(
                                    title: "Dependencies & profile breakdown",
                                    systemImage: "shippingbox",
                                    detail: dependenciesDetailLabel(report),
                                    isExpanded: $dependenciesExpanded
                                ) {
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
                                }
                            }
                            SectionDisclosure(
                                title: "Run evidence & capture coverage",
                                systemImage: "info.circle",
                                detail: coverage.compactSummary,
                                isExpanded: $evidenceExpanded
                            ) {
                                if detail.report == nil {
                                    Text("Only summary metadata remains. Task and phase comparisons are unavailable.")
                                        .font(.callout)
                                        .foregroundStyle(.secondary)
                                }
                                sources(detail.record)
                            }
                        }
                        .padding(24)
                    }
                    .onAppear {
                        configureDisclosures(for: detail, testState: testState)
                    }
                    .onChange(of: detail.record.id) { _, _ in
                        configureDisclosures(for: detail, testState: testState)
                    }
                    .onChange(of: viewModel.taskSearch) { _, newValue in
                        if !newValue.isEmpty { tasksExpanded = true }
                    }
                    .onChange(of: viewModel.taskResultFilter) { _, newValue in
                        if newValue != nil { tasksExpanded = true }
                    }
                    .task(id: AnalysisRequest(runID: detail.record.id, history: viewModel.builds)) {
                        loadedInsights = nil
                        insightIssue = nil
                        guard detail.record.eligible else { return }
                        do {
                            let result = try await viewModel.insights(for: detail.record)
                            if !Task.isCancelled { loadedInsights = result }
                        } catch {
                            if !Task.isCancelled { insightIssue = error.localizedDescription }
                        }
                    }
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

    private func configureDisclosures(for detail: BuildDetail, testState: TestExplorerState?) {
        guard initializedRecordID != detail.record.id else { return }
        initializedRecordID = detail.record.id
        changesExpanded = false
        dependenciesExpanded = false
        evidenceExpanded = false
        tasksExpanded = !viewModel.taskSearch.isEmpty || viewModel.taskResultFilter != nil
        if let testState {
            testsExpanded = testState.failedCount > 0 || testState.ambiguousRepeatCount > 0
        } else {
            testsExpanded = false
        }
    }

    private func hasChangesOrTiming(detail: BuildDetail) -> Bool {
        if insights != nil { return true }
        if let change = viewModel.recentChange, change.canCompareDuration, change.hasTaskEvidence { return true }
        if ElapsedAccounting.analyze(detail: detail) != nil { return true }
        if detail.record.context.reportSource?.isCurrentCapture == true { return true }
        return false
    }

    private func changesDetailLabel(detail: BuildDetail) -> String? {
        var parts: [String] = []
        if insights?.slow == true {
            parts.append("Typical baseline")
        } else if viewModel.recentChange?.baseline != nil {
            parts.append("Previous match")
        }
        if ElapsedAccounting.analyze(detail: detail) != nil { parts.append("Elapsed accounting") }
        if detail.record.context.reportSource?.isCurrentCapture == true { parts.append("Config cache") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var tasksDetailLabel: String? {
        if !viewModel.taskSearch.isEmpty || viewModel.taskResultFilter != nil {
            return "Filter active"
        }
        return "Timeline · outcomes · search"
    }

    private func testsDetailLabel(_ state: TestExplorerState) -> String {
        var parts: [String] = []
        if state.failedCount > 0 { parts.append("\(state.failedCount) failed") }
        if state.ambiguousRepeatCount > 0 { parts.append("\(state.ambiguousRepeatCount) ambiguous repeat") }
        if state.passedOnRetryCount > 0 { parts.append("\(state.passedOnRetryCount) passed on retry") }
        if parts.isEmpty {
            if state.passedCount > 0 { parts.append("\(state.passedCount) passed") }
            if state.skippedCount > 0 { parts.append("\(state.skippedCount) skipped") }
        }
        return parts.joined(separator: " · ")
    }

    private func hasDependenciesOrProfile(_ report: ProfileReport) -> Bool {
        report.dependencyGraphs != nil
            || !report.dependencyResolution.isEmpty
            || !report.configuration.isEmpty
            || !report.summary.phases.isEmpty
    }

    private func dependenciesDetailLabel(_ report: ProfileReport) -> String? {
        var parts: [String] = []
        if report.dependencyGraphs != nil { parts.append("Dependency graph") }
        if !report.dependencyResolution.isEmpty { parts.append("Resolution") }
        if !report.configuration.isEmpty { parts.append("Configuration") }
        if !report.summary.phases.isEmpty { parts.append("Phases") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func header(_ row: BuildRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                StatusBadge(outcome: row.outcome)
                Text(row.startedAt.runTimestamp).foregroundStyle(.secondary)
                Spacer()
                Menu {
                    Button("Pin as baseline A") {
                        viewModel.clearComparison()
                        Task { await viewModel.markForCompare(row.id) }
                    }
                    if viewModel.recentChange?.baseline != nil {
                        Button(row.eligible ? "Compare with previous match" : "Compare with last success") {
                            Task { await viewModel.compareWithPrevious() }
                        }
                    }
                    Button("Trends for this command") { viewModel.showTrends() }
                } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel("Run actions")
            }
            Text(row.commandKey).font(.title.weight(.semibold)).textSelection(.enabled)
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(row.durationLabel).font(.system(size: 30, weight: .semibold, design: .rounded)).fixedSize()
                Text(row.context.basis.rawValue).foregroundStyle(.secondary)
            }
        }
    }

    private func diagnosisCard(
        detail: BuildDetail,
        summary: RunDiagnosisSummary,
        proxy: ScrollViewProxy
    ) -> some View {
        let accent = diagnosisColor(for: summary.severity)
        let isProminent = summary.severity == .failure
            || summary.severity == .regression
            || summary.severity == .missingEvidence
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: diagnosisIcon(for: summary.severity))
                    .foregroundStyle(accent)
                    .accessibilityHidden(true)
                Text("Diagnosis")
                    .font(.caption.weight(.semibold))
                    .textCase(.uppercase)
                    .foregroundStyle(accent)
                Spacer()
                Text(diagnosisBadge(for: summary.severity))
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(accent.opacity(0.14), in: Capsule())
                    .foregroundStyle(accent)
            }

            Text(summary.headline)
                .font(.title3.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)

            Text(summary.magnitudeOrFailure)
                .font(.callout.monospacedDigit())
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

            if !summary.evidenceLimits.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Evidence limits")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ForEach(summary.evidenceLimits, id: \.self) { limit in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("•")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                            Text(limit)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.top, 2)
            }

            if let insightIssue {
                Text("Baseline analysis unavailable: \(insightIssue)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Next check")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(summary.nextCheckDetail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if isProminent {
                    Button(summary.nextCheckTitle) {
                        perform(summary.nextCheckAction, detail: detail, proxy: proxy)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityHint(summary.nextCheckDetail)
                } else {
                    Button(summary.nextCheckTitle) {
                        perform(summary.nextCheckAction, detail: detail, proxy: proxy)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityHint(summary.nextCheckDetail)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(accent.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(accent.opacity(0.28), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Diagnosis: \(summary.headline)")
    }

    private func perform(
        _ action: RunDiagnosisSummary.NextCheckAction,
        detail: BuildDetail,
        proxy: ScrollViewProxy
    ) {
        switch action {
        case .compareTypical:
            guard let insights, insights.run.id == detail.record.id else { return }
            Task { await viewModel.compareTypical(insights) }
        case .comparePrevious:
            Task { await viewModel.compareWithPrevious() }
        case .inspectFailedTests:
            testsExpanded = true
            withAnimation { proxy.scrollTo("tests-section", anchor: .top) }
        case .inspectFailedTask(let path):
            tasksExpanded = true
            viewModel.taskSearch = path
            if let task = detail.report?.tasks.first(where: { $0.path == path }) {
                inspected = task
            } else {
                withAnimation { proxy.scrollTo("tasks-section", anchor: .top) }
            }
        case .inspectLogOrJUnit:
            openSupplement()
        case .openCaptureRun:
            viewModel.showCaptureOnboarding = true
        case .showTrends:
            viewModel.showTrends()
        }
    }

    private func diagnosisColor(for severity: RunDiagnosisSummary.Severity) -> Color {
        switch severity {
        case .failure: .red
        case .regression: .orange
        case .improvement: .green
        case .steady: .accentColor
        case .missingEvidence: .secondary
        }
    }

    private func diagnosisIcon(for severity: RunDiagnosisSummary.Severity) -> String {
        switch severity {
        case .failure: "exclamationmark.octagon.fill"
        case .regression: "arrow.up.right.circle.fill"
        case .improvement: "arrow.down.right.circle.fill"
        case .steady: "checkmark.circle"
        case .missingEvidence: "questionmark.circle"
        }
    }

    private func diagnosisBadge(for severity: RunDiagnosisSummary.Severity) -> String {
        switch severity {
        case .failure: "Failure"
        case .regression: "Regression"
        case .improvement: "Faster"
        case .steady: "Steady"
        case .missingEvidence: "Missing evidence"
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
        let selectedResult = viewModel.taskResultFilter
        let rows = report.tasksByDuration.filter {
            (selectedResult == nil || $0.result == selectedResult) && (query.isEmpty
                || $0.path.localizedCaseInsensitiveContains(query)
                || $0.reasons.joined().localizedCaseInsensitiveContains(query)
                || ($0.cacheEligibility?.displayName.localizedCaseInsensitiveContains(query) ?? false)
                || ($0.cacheEligibilityReason?.localizedCaseInsensitiveContains(query) ?? false))
        }
        return RunPanel {
            Text("Tasks · \(rows.count)").font(.headline)
            HStack {
                TextField("Filter by task, reason, or cache eligibility", text: $viewModel.taskSearch).textFieldStyle(.roundedBorder)
                Picker("Result", selection: $viewModel.taskResultFilter) {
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

private struct SectionDisclosure<Content: View>: View {
    let title: String
    let systemImage: String
    var detail: String? = nil
    @Binding var isExpanded: Bool
    @ViewBuilder let content: Content

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 14) {
                content
            }
            .padding(.top, 10)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label(title, systemImage: systemImage)
                    .font(.headline)
                if let detail, !detail.isEmpty {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.background.secondary.opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.quaternary))
    }
}
