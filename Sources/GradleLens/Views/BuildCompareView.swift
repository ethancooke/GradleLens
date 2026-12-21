import GradleLensCore
import SwiftUI

struct BuildCompareView: View {
    @Bindable var viewModel: AppViewModel
    @State private var query = ""
    @State private var includeUnchanged = false

    var body: some View {
        if let diff = viewModel.comparison {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Text("Compare runs").font(.title2.bold())
                        Spacer()
                        Button("Swap A/B") { Task { await viewModel.swapComparison() } }
                        Button("Done") { viewModel.clearComparison() }.keyboardShortcut(.cancelAction)
                    }
                    verdict(diff)
                    TraceFindingsView(
                        findings: diff.traceFindings,
                        project: diff.candidate.projectID,
                        reference: "run A",
                        reuseByTask: reuseMap(diff)
                    )
                    if let change = diff.elapsedChange, abs(change.delta) >= 0.001 {
                        RunPanel {
                            ElapsedChangeView(change: change, related: [], viewModel: viewModel)
                                .id(change.candidate.id)
                        }
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: 14) {
                            side("A", diff.baseline).frame(minWidth: 240)
                            side("B", diff.candidate).frame(minWidth: 240)
                        }
                        VStack { side("A", diff.baseline); side("B", diff.candidate) }
                    }
                    InputComparisonView(
                        comparison: InputComparison(
                            comparison: diff,
                            intermediateRunCount: intermediateRunCount(for: diff)
                        )
                    )
                    EnvironmentDiffView(
                        comparison: EnvironmentComparator().compare(baseline: diff.baseline, candidate: diff.candidate)
                    )
                    if diff.baseline.context.reportSource?.isCurrentCapture == true
                        || diff.candidate.context.reportSource?.isCurrentCapture == true {
                        let baselineCC = ConfigurationCacheDiagnosis.from(record: diff.baseline)
                        let candidateCC = ConfigurationCacheDiagnosis.from(record: diff.candidate)
                        ConfigurationCacheView(
                            diagnosis: candidateCC,
                            comparison: ConfigurationCacheSequenceComparison(baseline: baselineCC, candidate: candidateCC)
                        )
                    }
                    if diff.hasTaskEvidence {
                        if !diff.cacheFlips.isEmpty {
                            reuseChanges(diff)
                        }
                        taskChanges(diff)
                        observed("Observed only in B", diff.appeared)
                        observed("Observed only in A", diff.disappeared)
                    } else {
                        RunPanel {
                            Label("Task comparison unavailable", systemImage: "info.circle").font(.headline)
                            Text("One or both snapshots are missing, partial or ambiguous. No additions or removals can be inferred.")
                        }
                    }
                    if !diff.phaseDeltas.isEmpty {
                        RunPanel {
                            Text("Profile measurements · B minus A").font(.headline)
                            ForEach(diff.phaseDeltas) { phase in
                                LabeledContent(phase.name, value: DurationFormat.signed(phase.delta))
                            }
                        }
                    }
                }.padding(24)
            }.navigationTitle("Compare")
        }
    }

    @ViewBuilder private func verdict(_ diff: BuildComparison) -> some View {
        if diff.canCompareDuration {
            let delta = diff.durationDelta
            let percent = diff.baseline.duration > 0
                ? " (\((abs(delta) / diff.baseline.duration).formatted(.percent.precision(.fractionLength(1)))))" : ""
            Text(abs(delta) < 0.0005 ? "Unchanged" :
                 "B took \(DurationFormat.display(delta)) \(delta > 0 ? "longer" : "less")\(percent)")
                .font(.title.bold()).foregroundStyle(delta > 0.0005 ? Color.orange : .primary)
            Text("The recorded settings match. Unrecorded inputs and defaults may differ. Timing uses \(diff.baseline.context.basis.rawValue.lowercased()).")
                .foregroundStyle(.secondary)
        } else {
            let differences = diff.candidate.differences(from: diff.baseline)
            RunPanel {
                Label("Compare evidence only", systemImage: "exclamationmark.triangle").font(.headline)
                if !differences.isEmpty { Text("Differences in \(differences.joined(separator: ", ")).") }
                if diff.baseline.outcome == .failed || diff.candidate.outcome == .failed {
                    Text("A failed run may stop early. Missing tasks may never have started.")
                } else if !diff.baseline.eligible || !diff.candidate.eligible {
                    Text("A run lacks verified success, compatible timing or complete context.")
                }
            }
        }
    }

    private func side(_ role: String, _ row: BuildRecord) -> some View {
        RunPanel {
            HStack {
                Text(role).bold()
                StatusBadge(outcome: row.outcome)
                Spacer()
                Text(row.durationLabel).font(.title3.monospacedDigit())
            }
            Text(row.commandKey).font(.headline)
            Text(row.startedAt.runTimestamp)
            Text(row.context.basis.rawValue)
            if !row.context.directory.isEmpty { Text("Directory · \(row.context.directory)") }
            Text(["Gradle \(row.gradleVersion ?? "unknown")", row.context.jdk.map { "JDK \($0)" },
                  row.context.workers.map { "\($0) workers" }, row.gitBranch, row.gitCommit.map { String($0.prefix(8)) }]
                .compactMap { $0 }.joined(separator: " · ")).foregroundStyle(.secondary)
            if !row.context.flags.isEmpty { Text(row.context.flags.joined(separator: " · ")).font(.caption) }
            if let issue = row.context.failure { Text(issue).foregroundStyle(.red) }
            Button("Inspect \(role)") {
                viewModel.clearComparison()
                Task { await viewModel.selectBuild(row.id) }
            }.buttonStyle(.link)
        }
    }

    private func intermediateRunCount(for diff: BuildComparison) -> Int {
        let low = min(diff.baseline.startedAt, diff.candidate.startedAt)
        let high = max(diff.baseline.startedAt, diff.candidate.startedAt)
        return viewModel.builds.count {
            $0.projectID == diff.candidate.projectID
                && $0.id != diff.baseline.id
                && $0.id != diff.candidate.id
                && $0.startedAt > low
                && $0.startedAt < high
        }
    }

    private func reuseMap(_ diff: BuildComparison) -> [String: ReuseExplanation] {
        Dictionary(diff.cacheFlips.compactMap { flip in
            flip.reuseExplanation.map { (flip.path, $0) }
        }, uniquingKeysWith: { first, _ in first })
    }

    private func reuseChanges(_ diff: BuildComparison) -> some View {
        let coincidingOptions = diff.traceFindings.filter { $0.attribution == .coincidingNotReported }
        return RunPanel {
            Label("Reuse changes · \(diff.cacheFlips.count)", systemImage: "arrow.triangle.2.circlepath").font(.headline)
            Text("Previous and current task outcomes beside Gradle's reported execution reason.")
                .font(.callout).foregroundStyle(.secondary)
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(diff.cacheFlips) { flip in
                    if let explanation = flip.reuseExplanation {
                        Divider()
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(flip.path).font(.body.monospaced()).textSelection(.enabled)
                                Spacer()
                                if let delta = flip.durationDelta {
                                    Text(DurationFormat.signed(delta)).monospacedDigit().bold()
                                }
                            }
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(explanation.transitionLabel)
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 7).padding(.vertical, 2)
                                    .background(.quaternary, in: Capsule())
                                    .fixedSize()
                                Text(explanation.reasonSummary)
                                    .font(.callout)
                                    .foregroundStyle(explanation.reasons.isEmpty ? Color.secondary : Color.primary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if !explanation.changedInputs.isEmpty {
                                Label("Gradle-reported input: \(explanation.changedInputs.joined(separator: ", "))",
                                      systemImage: "checkmark.circle")
                                    .font(.callout)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            } else {
                                Text("No specific changed input reported by Gradle.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            if !explanation.baselineReasons.isEmpty && explanation.baselineReasons != explanation.reasons {
                                Text("Previous run (A) · \(explanation.baselineReasons.joined(separator: ", "))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            if !coincidingOptions.isEmpty {
                let names = coincidingOptions.map(\.name).joined(separator: ", ")
                Text("Note: \(names) appeared in this comparison but was not reported by Gradle as a changed input for these tasks. See Coinciding command-line options above.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func taskChanges(_ diff: BuildComparison) -> some View {
        let rows = diff.sharedTaskDeltas.filter {
            (includeUnchanged || $0.baselineResult != $0.candidateResult || abs($0.durationDelta ?? 0) >= 0.0005)
                && (query.isEmpty || $0.path.localizedCaseInsensitiveContains(query))
        }
        return RunPanel {
            Text("Shared tasks · \(diff.sharedTaskDeltas.count)").font(.headline)
            Text("\(diff.cacheFlips.count) changed reuse state. Task times may overlap and do not add up to elapsed time.")
                .foregroundStyle(.secondary)
            HStack {
                TextField("Filter tasks", text: $query).textFieldStyle(.roundedBorder)
                Toggle("Include unchanged", isOn: $includeUnchanged)
            }
            if rows.isEmpty { Text("No matching changes.").foregroundStyle(.secondary) }
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(rows) { task in
                    Divider()
                    HStack {
                        Text(task.path).font(.body.monospaced()).textSelection(.enabled)
                        Spacer()
                        Text(DurationFormat.signed(task.durationDelta ?? 0)).monospacedDigit().bold()
                    }
                    Text("A   \(task.baselineResult?.displayName ?? "—")  \(DurationFormat.display(task.baselineDuration ?? 0))    →    B   \(task.candidateResult?.displayName ?? "—")  \(DurationFormat.display(task.candidateDuration ?? 0))")
                        .font(.callout.monospacedDigit())
                    if !task.reasons.isEmpty {
                        Text("B · \(task.reasons.joined(separator: ", "))").foregroundStyle(.secondary)
                    } else if task.cacheFlipped {
                        Text("B · No execution reason reported by Gradle").foregroundStyle(.secondary)
                    }
                    if !task.changedInputs.isEmpty {
                        Label("Gradle-reported input: \(task.changedInputs.joined(separator: ", "))", systemImage: "checkmark.circle")
                            .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
            }
        }
    }

    @ViewBuilder private func observed(_ title: String, _ tasks: [ProfileTask]) -> some View {
        if !tasks.isEmpty {
            RunPanel {
                DisclosureGroup("\(title) · \(tasks.count)") {
                    ForEach(tasks) { task in
                        LabeledContent(task.path, value: DurationFormat.display(task.duration))
                    }
                }
            }
        }
    }
}
