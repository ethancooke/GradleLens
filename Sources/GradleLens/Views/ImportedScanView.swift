import GradleLensCore
import SwiftUI

public struct ImportedScanView: View {
    public let workspace: ImportedScanWorkspace

    @State private var taskQuery = ""
    @State private var includeUnchanged = false
    @State private var showTests = false
    @State private var showDependencies = false

    public init(workspace: ImportedScanWorkspace) {
        self.workspace = workspace
    }

    public var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                isolationBanner
                if workspace.bundle.kind == .comparison, let diff = workspace.comparison {
                    comparisonContent(diff)
                } else if let detail = workspace.details.first, let run = workspace.bundle.runs.first {
                    singleRunContent(run: run, detail: detail)
                } else {
                    RunPanel {
                        Label("No imported run available", systemImage: "exclamationmark.triangle")
                            .font(.headline)
                        Text("This shared scan bundle did not contain any displayable runs.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(24)
        }
        .navigationTitle(navigationTitle)
    }

    private var navigationTitle: String {
        if workspace.bundle.kind == .comparison {
            return "Shared comparison"
        }
        return workspace.bundle.runs.first?.projectLabel ?? "Shared scan"
    }

    private var isolationBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label("Shared scan · Isolated from local baselines", systemImage: "lock.shield")
                    .font(.headline)
                Spacer()
                Text("Schema v\(workspace.bundle.schemaVersion)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Text(workspace.isolationNotice)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Text(bundleMetadataSummary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.accentColor.opacity(0.28)))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            "Shared scan, isolated from local baselines. \(workspace.isolationNotice) \(bundleMetadataSummary)"
        )
    }

    private var bundleMetadataSummary: String {
        var parts = [
            "Bundle \(String(workspace.id.uuidString.prefix(8)).lowercased())",
            "Exported \(workspace.bundle.exportedAt.runTimestamp)",
            "Collector \(workspace.bundle.exporterCollectorVersion)"
        ]
        if workspace.bundle.privateDiagnosticsExcluded {
            parts.append("Private diagnostics excluded")
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func singleRunContent(run: PortableScanRun, detail: BuildDetail) -> some View {
        RunPanel {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(run.projectLabel)
                        .font(.title2.bold())
                        .textSelection(.enabled)
                    Text(detail.record.commandKey)
                        .font(.headline.monospaced())
                        .textSelection(.enabled)
                }
                Spacer()
                StatusBadge(outcome: detail.record.outcome)
            }

            HStack(spacing: 20) {
                RunMetric("Duration", detail.record.durationLabel)
                RunMetric("Timing basis", detail.record.context.basis.rawValue)
                if let taskCount = detail.report?.tasks.count {
                    RunMetric("Tasks", "\(taskCount)")
                }
            }

            Text(runEnvironmentLine(detail.record))
                .font(.callout)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)

            if !run.tags.isEmpty || run.trigger != nil {
                HStack(spacing: 8) {
                    if let trigger = run.trigger, !trigger.isEmpty {
                        Text("Trigger: \(trigger)")
                            .font(.caption)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(.quaternary, in: Capsule())
                    }
                    ForEach(run.tags, id: \.self) { tag in
                        Text(tag)
                            .font(.caption)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(.quaternary, in: Capsule())
                    }
                }
            }

            if !detail.record.context.flags.isEmpty {
                Text(detail.record.context.flags.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let failure = detail.record.context.failure, !failure.isEmpty {
                Text(failure)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text("Started \(detail.record.startedAt.runTimestamp)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }

        if let report = detail.report {
            singleRunTasksPanel(report.tasks)
            if let tests = report.testExecutions, !tests.isEmpty {
                testsPanel(tests, title: "Recorded tests · \(tests.count)")
            }
            if let graphs = report.dependencyGraphs, !graphs.isEmpty {
                dependencyGraphsPanel(graphs, title: "Resolved dependencies · \(graphs.count)")
            }
        } else {
            RunPanel {
                Label("Task breakdown omitted", systemImage: "info.circle")
                    .font(.headline)
                Text("This shared scan does not include task-level timing details.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func singleRunTasksPanel(_ tasks: [ProfileTask]) -> some View {
        let filtered = tasks
            .filter { taskQuery.isEmpty || $0.path.localizedCaseInsensitiveContains(taskQuery) }
            .sorted { $0.duration > $1.duration }

        return RunPanel {
            HStack {
                Text("Tasks · \(tasks.count)").font(.headline)
                Spacer()
                Text("Read-only snapshot")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if tasks.isEmpty {
                Text("No tasks were recorded in this shared scan.")
                    .foregroundStyle(.secondary)
            } else {
                TextField("Filter tasks", text: $taskQuery)
                    .textFieldStyle(.roundedBorder)
                if filtered.isEmpty {
                    Text("No tasks match the current filter.")
                        .foregroundStyle(.secondary)
                } else {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(filtered) { task in
                            Divider()
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text(task.path)
                                        .font(.body.monospaced())
                                        .textSelection(.enabled)
                                    Spacer()
                                    TaskResultBadge(result: task.result)
                                    Text(DurationFormat.display(task.duration))
                                        .monospacedDigit()
                                        .bold()
                                }
                                if let offset = task.startOffset {
                                    Text("Start +\(DurationFormat.display(offset))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                if !task.reasons.isEmpty {
                                    Text(task.reasons.joined(separator: " · "))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                if let inputs = task.changedInputs, !inputs.isEmpty {
                                    Text("Gradle reported changed inputs: \(inputs.joined(separator: ", "))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func comparisonContent(_ diff: BuildComparison) -> some View {
        comparisonVerdict(diff)

        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 14) {
                if workspace.bundle.runs.indices.contains(0) {
                    comparisonSide("Run A", run: workspace.bundle.runs[0], record: diff.baseline)
                        .frame(minWidth: 240)
                }
                if workspace.bundle.runs.indices.contains(1) {
                    comparisonSide("Run B", run: workspace.bundle.runs[1], record: diff.candidate)
                        .frame(minWidth: 240)
                }
            }
            VStack(spacing: 14) {
                if workspace.bundle.runs.indices.contains(0) {
                    comparisonSide("Run A", run: workspace.bundle.runs[0], record: diff.baseline)
                }
                if workspace.bundle.runs.indices.contains(1) {
                    comparisonSide("Run B", run: workspace.bundle.runs[1], record: diff.candidate)
                }
            }
        }

        EnvironmentDiffView(
            comparison: EnvironmentComparator().compare(baseline: diff.baseline, candidate: diff.candidate),
            baselineLabel: "Run A",
            candidateLabel: "Run B"
        )

        if diff.hasTaskEvidence {
            if !diff.cacheFlips.isEmpty {
                reuseChangesPanel(diff)
            }
            sharedTaskChangesPanel(diff)
            observedTasksPanel("Observed only in Run B", diff.appeared)
            observedTasksPanel("Observed only in Run A", diff.disappeared)
        } else {
            RunPanel {
                Label("Task comparison unavailable", systemImage: "info.circle").font(.headline)
                Text("One or both shared runs are missing task data, are partial, or have ambiguous task entries.")
                    .foregroundStyle(.secondary)
            }
        }

        if !diff.phaseDeltas.isEmpty {
            RunPanel {
                Text("Profile measurements · B minus A").font(.headline)
                ForEach(diff.phaseDeltas) { phase in
                    LabeledContent(phase.name, value: DurationFormat.signed(phase.delta))
                        .font(.callout.monospacedDigit())
                }
            }
        }
    }

    @ViewBuilder
    private func comparisonVerdict(_ diff: BuildComparison) -> some View {
        RunPanel {
            if diff.canCompareDuration {
                let delta = diff.durationDelta
                let percent = diff.baseline.duration > 0
                    ? " (\((abs(delta) / diff.baseline.duration).formatted(.percent.precision(.fractionLength(1)))))"
                    : ""
                Text(
                    abs(delta) < 0.0005
                        ? "Unchanged duration"
                        : "Run B took \(DurationFormat.display(delta)) \(delta > 0 ? "longer" : "less")\(percent)"
                )
                .font(.title.bold())
                .foregroundStyle(delta > 0.0005 ? Color.orange : .primary)
                Text(
                    "Recorded settings match within this shared bundle. Unrecorded inputs may differ. Timing uses \(diff.baseline.context.basis.rawValue.lowercased())."
                )
                .foregroundStyle(.secondary)
            } else {
                let differences = diff.candidate.differences(from: diff.baseline)
                Label("Compare evidence only", systemImage: "exclamationmark.triangle")
                    .font(.headline)
                if !differences.isEmpty {
                    Text("Differences in \(differences.joined(separator: ", ")).")
                        .foregroundStyle(.secondary)
                }
                if diff.baseline.outcome == .failed || diff.candidate.outcome == .failed {
                    Text("A failed run may stop early. Missing tasks may never have started.")
                        .foregroundStyle(.secondary)
                } else if !diff.baseline.eligible || !diff.candidate.eligible {
                    Text("One or both runs lack verified success, compatible timing, or complete context.")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func comparisonSide(_ role: String, run: PortableScanRun, record: BuildRecord) -> some View {
        RunPanel {
            HStack {
                Text(role).bold()
                Text(run.projectLabel)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                StatusBadge(outcome: record.outcome)
                Spacer()
                Text(record.durationLabel)
                    .font(.title3.monospacedDigit())
            }
            Text(record.commandKey).font(.headline.monospaced()).textSelection(.enabled)
            Text(record.startedAt.runTimestamp).font(.caption).foregroundStyle(.secondary)
            Text(runEnvironmentLine(record))
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            if !run.tags.isEmpty || run.trigger != nil {
                Text(([run.trigger.map { "Trigger: \($0)" }].compactMap { $0 } + run.tags).joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !record.context.flags.isEmpty {
                Text(record.context.flags.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let failure = record.context.failure, !failure.isEmpty {
                Text(failure).font(.caption).foregroundStyle(.red)
            }
        }
    }

    private func reuseChangesPanel(_ diff: BuildComparison) -> some View {
        RunPanel {
            Label("Reuse changes · \(diff.cacheFlips.count)", systemImage: "arrow.triangle.2.circlepath")
                .font(.headline)
            Text("Previous and current task outcomes beside Gradle's reported execution reason.")
                .font(.callout)
                .foregroundStyle(.secondary)
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(diff.cacheFlips) { flip in
                    if let explanation = flip.reuseExplanation {
                        Divider()
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(flip.path)
                                    .font(.body.monospaced())
                                    .textSelection(.enabled)
                                Spacer()
                                if let delta = flip.durationDelta {
                                    Text(DurationFormat.signed(delta))
                                        .monospacedDigit()
                                        .bold()
                                }
                            }
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(explanation.transitionLabel)
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(.quaternary, in: Capsule())
                                    .fixedSize()
                                Text(explanation.reasonSummary)
                                    .font(.callout)
                                    .foregroundStyle(explanation.reasons.isEmpty ? Color.secondary : Color.primary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if !explanation.changedInputs.isEmpty {
                                Text("Gradle-reported input: \(explanation.changedInputs.joined(separator: ", "))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }

    private func sharedTaskChangesPanel(_ diff: BuildComparison) -> some View {
        let rows = diff.sharedTaskDeltas.filter {
            (includeUnchanged || $0.baselineResult != $0.candidateResult || abs($0.durationDelta ?? 0) >= 0.0005)
                && (taskQuery.isEmpty || $0.path.localizedCaseInsensitiveContains(taskQuery))
        }
        return RunPanel {
            Text("Shared tasks · \(diff.sharedTaskDeltas.count)").font(.headline)
            Text("\(diff.cacheFlips.count) changed reuse state. Task times may overlap and do not sum to elapsed time.")
                .foregroundStyle(.secondary)
            HStack {
                TextField("Filter tasks", text: $taskQuery).textFieldStyle(.roundedBorder)
                Toggle("Include unchanged", isOn: $includeUnchanged)
            }
            if rows.isEmpty {
                Text("No matching task changes.").foregroundStyle(.secondary)
            } else {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(rows) { task in
                        Divider()
                        HStack {
                            Text(task.path).font(.body.monospaced()).textSelection(.enabled)
                            Spacer()
                            Text(DurationFormat.signed(task.durationDelta ?? 0))
                                .monospacedDigit()
                                .bold()
                        }
                        Text(
                            "A \(task.baselineResult?.displayName ?? "—") \(DurationFormat.display(task.baselineDuration ?? 0))  →  B \(task.candidateResult?.displayName ?? "—") \(DurationFormat.display(task.candidateDuration ?? 0))"
                        )
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func observedTasksPanel(_ title: String, _ tasks: [ProfileTask]) -> some View {
        if !tasks.isEmpty {
            RunPanel {
                DisclosureGroup("\(title) · \(tasks.count)") {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(tasks) { task in
                            LabeledContent(task.path, value: DurationFormat.display(task.duration))
                                .font(.callout.monospacedDigit())
                        }
                    }
                    .padding(.top, 6)
                }
            }
        }
    }

    private func testsPanel(_ tests: [TestAttemptRecord], title: String) -> some View {
        let passed = tests.filter { $0.outcome == .passed }.count
        let failed = tests.filter { $0.outcome == .failed }.count
        let skipped = tests.filter { $0.outcome == .skipped }.count

        return RunPanel {
            DisclosureGroup(title, isExpanded: $showTests) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("\(passed) passed · \(failed) failed · \(skipped) skipped")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ForEach(tests.prefix(200)) { attempt in
                        Divider()
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("\(attempt.className).\(attempt.testName)")
                                .font(.callout.monospaced())
                                .textSelection(.enabled)
                            Spacer()
                            Text(attempt.outcome.displayName)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(attempt.outcome == .failed ? Color.red : .secondary)
                            Text(DurationFormat.display(attempt.duration))
                                .font(.caption.monospacedDigit())
                        }
                    }
                    if tests.count > 200 {
                        Text("Showing first 200 of \(tests.count) recorded test attempts.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.top, 6)
            }
            .font(.headline)
        }
    }

    private func dependencyGraphsPanel(_ graphs: [ResolvedConfigurationGraph], title: String) -> some View {
        RunPanel {
            DisclosureGroup(title, isExpanded: $showDependencies) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(graphs) { graph in
                        Divider()
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(graph.configurationPath)
                                    .font(.callout.monospaced())
                                    .textSelection(.enabled)
                                Text(
                                    "\(graph.phase.displayName) · \(graph.edges.count) edges · \(graph.conflictCount) conflicts · \(graph.unresolvedCount) unresolved"
                                )
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if let duration = graph.duration {
                                Text(DurationFormat.display(duration))
                                    .font(.caption.monospacedDigit())
                            }
                        }
                    }
                }
                .padding(.top, 6)
            }
            .font(.headline)
        }
    }

    private func runEnvironmentLine(_ record: BuildRecord) -> String {
        [
            "Gradle \(record.gradleVersion ?? "unknown")",
            record.context.jdk.map { "JDK \($0)" },
            record.context.workers.map { "\($0) workers" },
            record.gitBranch,
            record.gitCommit.map { String($0.prefix(8)) }
        ]
        .compactMap { $0 }
        .joined(separator: " · ")
    }
}
