import GradleLensCore
import SwiftUI

struct BuildInsightsView: View {
    let insights: BuildInsights
    let viewModel: AppViewModel
    let overview: Bool
    @State private var expanded = false
    @State private var evidence = false
    @State private var inspected: ProfileTask?

    var body: some View {
        let run = insights.run
        let findings = insights.findings
        let change = insights.breakdowns.first { $0.candidate.id == run.id }
        let limit = change == nil ? 3 : 0
        RunPanel {
            HStack {
                Label(headline, systemImage: insights.slow ? "arrow.up.right.circle.fill" : "waveform.path.ecg")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(insights.slow ? Color.orange : Color.primary)
                Spacer()
                if overview {
                    Button("Inspect run") { Task { await viewModel.inspectRun(run.id) } }
                }
            }
            if overview {
                Text("Latest matching success · \(run.startedAt.formatted()) · \(run.context.basis.rawValue)")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let median = insights.median {
                Text("\(run.durationLabel) vs \(DurationFormat.display(median)) median · \(insights.baseline.count) earlier matches")
                    .font(.body.weight(.medium)).monospacedDigit()
            } else {
                Text("\(run.durationLabel) · \(insights.baseline.count) earlier matches. Five are needed to flag a slowdown.")
                    .foregroundStyle(.secondary)
            }
            if let reuse = insights.reuse, !findings.contains(where: { $0.kind == .reuse }) {
                Text("Task reuse · \(TrendMetric.reuse.display(reuse))").font(.callout)
                    .help(TrendMetric.reuse.explanation)
            }
            if !insights.changedSettings.isEmpty, let reference = insights.settingsReference {
                Button {
                    Task { await viewModel.inspectRun(reference.id) }
                } label: {
                    Label("Different \(insights.changedSettings.joined(separator: ", ")) from the preceding success for these tasks",
                          systemImage: "arrow.triangle.branch")
                }.buttonStyle(.link)
            }
            TraceFindingsView(
                findings: insights.traceFindings,
                project: run.projectID,
                reference: insights.representative == nil ? "the previous match" : "the run nearest the median",
                reuseByTask: reuseMap(insights.findings)
            )
            if let change {
                Divider()
                ElapsedChangeView(change: change,
                                  related: insights.breakdowns.count == insights.slowRuns.count ? insights.breakdowns : [change],
                                  viewModel: viewModel)
            } else if insights.slow {
                Text("Missing or incomplete task intervals prevent a timing breakdown. Check the recorded evidence.")
                    .foregroundStyle(.secondary)
            }
            ForEach(Array(findings.prefix(expanded ? findings.count : limit)), id: \.self) { finding in
                Divider()
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: icon(finding.kind)).foregroundStyle(.secondary).frame(width: 20)
                    VStack(alignment: .leading, spacing: 4) {
                        if let path = finding.task {
                            Button(path) {
                                Task {
                                    do { inspected = try await viewModel.taskForFinding(path, run: run) }
                                    catch { viewModel.errorMessage = error.localizedDescription }
                                }
                            }.buttonStyle(.link).font(.body.monospaced().weight(.medium))
                        } else {
                            Text(finding.title).fontWeight(.medium)
                        }
                        if finding.kind == .reran, let prev = finding.previousOutcome, let curr = finding.currentOutcome {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text("\(prev.displayName) → \(curr.displayName)")
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(.quaternary, in: Capsule())
                                    .fixedSize()
                                Text(finding.reasons.isEmpty ? "No execution reason reported" : finding.reasons.joined(separator: ", "))
                                    .font(.callout)
                                    .foregroundStyle(finding.reasons.isEmpty ? Color.secondary : Color.primary)
                            }
                            if !finding.changedInputs.isEmpty {
                                Label("Gradle-reported input: \(finding.changedInputs.joined(separator: ", "))",
                                      systemImage: "checkmark.circle")
                                    .font(.callout).textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Text(finding.evidence).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if findings.count > limit {
                Button(expanded ? "Show fewer findings" : "Show \(findings.count - limit) more findings") {
                    expanded.toggle()
                }.buttonStyle(.link)
            }
            if change == nil && !findings.isEmpty {
                Text("Task times can overlap. These observations cannot establish time saved or a single cause.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                if let typical = insights.representative {
                    Button("Compare with typical run") { Task { await viewModel.compareTypical(insights) } }
                        .help("Compare with the actual run closest to the median · \(typical.startedAt.runTimestamp)")
                }
                Button("Review baseline") { evidence = true }.buttonStyle(.link)
            }
        }
        .sheet(item: $inspected) { task in TaskInspector(viewModel: viewModel, task: task, record: run) }
        .sheet(isPresented: $evidence) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Baseline for \(run.commandKey)").font(.title2.bold())
                    Spacer()
                    Button("Done") { evidence = false }.keyboardShortcut(.defaultAction)
                }
                Text("Up to 20 earlier successes across all history with matching recorded settings, branch and timing basis. Inputs and unrecorded options may differ.")
                if let threshold = insights.threshold {
                    Text("Slow above \(DurationFormat.display(threshold)) · Median plus the largest of 500ms, 20% of the median or three median absolute deviations.")
                    if insights.sustained { Text("The last three matching successes all exceeded this threshold. They are excluded from this baseline.") }
                }
                List(insights.baseline) { row in
                    HStack {
                        Text(row.startedAt.runTimestamp)
                        if row.id == insights.representative?.id { Text("Closest to median").foregroundStyle(.secondary) }
                        Spacer()
                        Text(row.durationLabel).monospacedDigit()
                        Button("Inspect") {
                            evidence = false
                            Task { await viewModel.inspectRun(row.id) }
                        }
                    }
                }.overlay {
                    if insights.baseline.isEmpty { Text("No earlier matches").foregroundStyle(.secondary) }
                }
            }.padding(20).frame(width: 560, height: 420)
        }
    }

    private var headline: String {
        if let median = insights.median, insights.slow {
            let extra = DurationFormat.display(insights.run.duration - median)
            return insights.sustained ? "3 consecutive slow matches · Latest +\(extra)" : "\(extra) slower than usual"
        }
        return insights.median == nil ? "Building a baseline" : "No slowdown detected"
    }

    private func reuseMap(_ findings: [BuildFinding]) -> [String: ReuseExplanation] {
        Dictionary(findings.compactMap { finding in
            guard finding.kind == .reran,
                  let task = finding.task,
                  let prev = finding.previousOutcome,
                  let curr = finding.currentOutcome else { return nil }
            return (task, ReuseExplanation(previousOutcome: prev, currentOutcome: curr,
                                           reasons: finding.reasons, changedInputs: finding.changedInputs))
        }, uniquingKeysWith: { first, _ in first })
    }

    private func icon(_ kind: BuildFinding.Kind) -> String {
        switch kind {
        case .hotspot: "flame"
        case .newTask: "plus.circle"
        case .reuse, .reran: "arrow.triangle.2.circlepath"
        case .overlap: "rectangle.on.rectangle"
        default: "clock"
        }
    }
}
