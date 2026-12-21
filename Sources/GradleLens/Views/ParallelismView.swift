import GradleLensCore
import SwiftUI

struct ParallelismView: View {
    private enum Mode {
        case single(profile: ConcurrencyProfile, title: String)
        case comparison(comparison: ParallelismComparison, baselineLabel: String, candidateLabel: String)
    }

    private let mode: Mode

    init(profile: ConcurrencyProfile, title: String = "Parallelism") {
        mode = .single(profile: profile, title: title)
    }

    init(
        comparison: ParallelismComparison,
        baselineLabel: String = "Run A",
        candidateLabel: String = "Run B"
    ) {
        mode = .comparison(comparison: comparison, baselineLabel: baselineLabel, candidateLabel: candidateLabel)
    }

    var body: some View {
        switch mode {
        case .single(let profile, let title):
            singleRunBody(profile: profile, title: title)
        case .comparison(let comparison, let baselineLabel, let candidateLabel):
            comparisonBody(comparison: comparison, baselineLabel: baselineLabel, candidateLabel: candidateLabel)
        }
    }

    private func singleRunBody(profile: ConcurrencyProfile, title: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            RunPanel {
                HStack(alignment: .firstTextBaseline) {
                    Label(title, systemImage: "chart.bar.xaxis")
                        .font(.headline)
                    Spacer()
                    Text("\(profile.observedTaskCount) of \(profile.taskCount) tasks timed")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 12)], alignment: .leading, spacing: 10) {
                    RunMetric("Peak concurrency", "\(profile.peakConcurrency)×")
                    RunMetric("Avg concurrency", formattedRatio(profile.averageConcurrency))
                    RunMetric("Overlap work", DurationFormat.display(profile.overlapWork))
                    RunMetric("Task work", DurationFormat.display(profile.work))
                    RunMetric("Busy time", DurationFormat.display(profile.busy))
                    RunMetric("Task span", DurationFormat.display(profile.span))
                }

                concurrencyChart(
                    profile: profile,
                    maxTime: max(profile.span, 0.001),
                    maxConcurrency: max(profile.peakConcurrency, 1),
                    label: title
                )
            }

            criticalPathPanel(result: profile.criticalPath, graph: profile.graph)
        }
    }

    private func comparisonBody(
        comparison: ParallelismComparison,
        baselineLabel: String,
        candidateLabel: String
    ) -> some View {
        let sharedMaxTime = max(comparison.baseline.span, comparison.candidate.span, 0.001)
        let sharedMaxConcurrency = max(comparison.baseline.peakConcurrency, comparison.candidate.peakConcurrency, 1)

        return VStack(alignment: .leading, spacing: 14) {
            RunPanel {
                HStack(alignment: .firstTextBaseline) {
                    Label("Parallelism comparison", systemImage: "arrow.triangle.branch")
                        .font(.headline)
                    Spacer()
                    driverBadge(comparison.driver)
                }

                Text(comparison.driver.explanation)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], alignment: .leading, spacing: 10) {
                    RunMetric("Slower individual work", DurationFormat.signed(comparison.slowerIndividualWorkDelta))
                    RunMetric("Lost overlap", DurationFormat.signed(comparison.lostOverlapDelta))
                    RunMetric("Gap delta", DurationFormat.signed(comparison.gapDelta))
                    RunMetric("Task span delta", DurationFormat.signed(comparison.spanDelta))
                }

                Divider()

                VStack(alignment: .leading, spacing: 10) {
                    concurrencyChart(
                        profile: comparison.baseline,
                        maxTime: sharedMaxTime,
                        maxConcurrency: sharedMaxConcurrency,
                        label: "\(baselineLabel) (peak \(comparison.baseline.peakConcurrency)×, overlap \(DurationFormat.display(comparison.baseline.overlapWork)))"
                    )
                    concurrencyChart(
                        profile: comparison.candidate,
                        maxTime: sharedMaxTime,
                        maxConcurrency: sharedMaxConcurrency,
                        label: "\(candidateLabel) (peak \(comparison.candidate.peakConcurrency)×, overlap \(DurationFormat.display(comparison.candidate.overlapWork)))"
                    )
                }

                Text("Task span delta = slower individual work + lost overlap + gap delta.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !comparison.slowerTasks.isEmpty {
                RunPanel {
                    Label("Slower individual tasks · \(comparison.slowerTasks.count)", systemImage: "tortoise")
                        .font(.headline)
                    ForEach(comparison.slowerTasks.prefix(8)) { item in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(item.taskPath)
                                .font(.system(.callout, design: .monospaced))
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                            Spacer()
                            Text("\(DurationFormat.display(item.baselineDuration)) → \(DurationFormat.display(item.candidateDuration))")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Text(DurationFormat.signed(item.delta))
                                .font(.callout.monospacedDigit().weight(.semibold))
                                .foregroundStyle(Color.orange)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(
                            "\(item.taskPath) changed from \(DurationFormat.display(item.baselineDuration)) to \(DurationFormat.display(item.candidateDuration)), delta \(DurationFormat.signed(item.delta))"
                        )
                    }
                }
            }

            serializedPairsPanel(comparison.serializedPairs, baselineLabel: baselineLabel, candidateLabel: candidateLabel)

            criticalPathPanel(result: comparison.criticalPath, graph: comparison.graph)
        }
    }

    private func serializedPairsPanel(
        _ pairs: [SerializedTaskPair],
        baselineLabel: String,
        candidateLabel: String
    ) -> some View {
        RunPanel {
            HStack(alignment: .firstTextBaseline) {
                Label("Serialized task pairs · \(pairs.count)", systemImage: "line.3.horizontal.decrease")
                    .font(.headline)
                Spacer()
                Text("Overlap > 10ms in \(baselineLabel), ≤ 1ms in \(candidateLabel)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if pairs.isEmpty {
                Text("No task pairs stopped overlapping between \(baselineLabel) and \(candidateLabel).")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(pairs) { pair in
                    serializedPairRow(pair, baselineLabel: baselineLabel, candidateLabel: candidateLabel)
                    if pair.id != pairs.last?.id {
                        Divider()
                    }
                }
            }
        }
    }

    private func serializedPairRow(
        _ pair: SerializedTaskPair,
        baselineLabel: String,
        candidateLabel: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(pair.firstTask) → \(pair.secondTask)")
                    .font(.system(.callout, design: .monospaced))
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Spacer()
                edgeProvenanceBadge(pair.orderingEdge)
            }

            HStack(spacing: 14) {
                Text("\(baselineLabel) overlap: \(DurationFormat.display(pair.overlapInBaseline))")
                Text("\(candidateLabel) overlap: \(DurationFormat.display(pair.overlapInCandidate))")
                if pair.gapInCandidate >= 0.001 {
                    Text("Gap in \(candidateLabel): \(DurationFormat.display(pair.gapInCandidate))")
                }
                if let edge = pair.orderingEdge {
                    let location = edge.sourceLocation.map { " (\($0))" } ?? ""
                    Text("\(edge.kind.displayName)\(location)")
                }
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)

            if pair.orderingEdge?.provenance == .scriptRuleReference {
                Text("Script text reference only. Not proof of a complete Gradle task graph edge.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private func criticalPathPanel(result: CriticalPathResult, graph: TaskDependencyGraph?) -> some View {
        RunPanel {
            HStack(alignment: .firstTextBaseline) {
                Label("Critical path", systemImage: "point.topleft.down.curvedto.point.bottomright.up")
                    .font(.headline)
                Spacer()
                switch result {
                case .verified:
                    statusCapsule("Verified graph", systemImage: "checkmark.seal.fill", color: .green)
                case .unavailable:
                    statusCapsule("Unavailable", systemImage: "questionmark.circle", color: .secondary)
                }
            }

            switch result {
            case .verified(let tasks, let totalDuration, let edges):
                LabeledContent("Total critical path duration") {
                    Text(DurationFormat.display(totalDuration))
                        .font(.callout.monospacedDigit().weight(.semibold))
                }
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(tasks.enumerated()), id: \.offset) { index, task in
                        HStack(spacing: 8) {
                            Text("\(index + 1).")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 22, alignment: .trailing)
                            Text(task)
                                .font(.system(.callout, design: .monospaced))
                                .textSelection(.enabled)
                            if index > 0, index - 1 < edges.count {
                                Text("via \(edges[index - 1].kind.displayName)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            case .unavailable(let reason):
                Label("Critical path unavailable — complete task dependency graph not recorded", systemImage: "exclamationmark.circle")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let note = graph?.completenessNote, note != reason {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func concurrencyChart(
        profile: ConcurrencyProfile,
        maxTime: TimeInterval,
        maxConcurrency: Int,
        label: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)

            Canvas { context, size in
                guard maxTime > 0, maxConcurrency > 0 else { return }
                let bgRect = CGRect(origin: .zero, size: size)
                context.fill(Path(roundedRect: bgRect, cornerRadius: 6), with: .color(Color.secondary.opacity(0.08)))

                let origin = profile.firstOffset
                for slice in profile.slices {
                    let startX = ((slice.startOffset - origin) / maxTime) * size.width
                    let endX = ((slice.endOffset - origin) / maxTime) * size.width
                    let width = max(1, endX - startX)
                    let heightFraction = CGFloat(slice.concurrency) / CGFloat(maxConcurrency)
                    let barHeight = max(2, heightFraction * (size.height - 6))
                    let barRect = CGRect(
                        x: startX,
                        y: size.height - barHeight,
                        width: width,
                        height: barHeight
                    )
                    let color: Color = slice.concurrency > 1 ? .teal : .orange.opacity(0.8)
                    context.fill(Path(barRect), with: .color(color))
                }
            }
            .frame(height: 52)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.18)))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(
                "\(label). Peak concurrency \(profile.peakConcurrency), average concurrency \(formattedRatio(profile.averageConcurrency)), overlap \(DurationFormat.display(profile.overlapWork)), task span \(DurationFormat.display(profile.span))."
            )

            HStack {
                Text("0ms")
                Spacer()
                Text(DurationFormat.display(maxTime))
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }

    private func driverBadge(_ driver: ParallelismDriver) -> some View {
        let color: Color = switch driver {
        case .slowerWorkOnly: .orange
        case .lostOverlapOnly: .blue
        case .bothSlowerWorkAndLostOverlap: .red
        case .noRegression: .green
        }
        return Text(driver.displayName)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }

    @ViewBuilder
    private func edgeProvenanceBadge(_ edge: TaskOrderingEdge?) -> some View {
        if let edge {
            switch edge.provenance {
            case .verifiedTaskGraph:
                statusCapsule("Verified edge", systemImage: "checkmark.seal.fill", color: .green)
            case .scriptRuleReference:
                statusCapsule("Script rule clue", systemImage: "doc.text.magnifyingglass", color: .orange)
            }
        } else {
            statusCapsule("No recorded edge", systemImage: "minus.circle", color: .secondary)
        }
    }

    private func statusCapsule(_ text: String, systemImage: String, color: Color) -> some View {
        Label(text, systemImage: systemImage)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
            .foregroundStyle(color)
    }

    private func formattedRatio(_ value: Double) -> String {
        guard value.isFinite else { return "—" }
        return String(format: "%.2f×", value)
    }
}
