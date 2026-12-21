import GradleLensCore
import SwiftUI

struct ElapsedAccountingView: View {
    let accounting: ElapsedAccounting

    var body: some View {
        RunPanel {
            header
            metricsStrip
            workNote
            notesSection
            if !accounting.intervals.isEmpty {
                stackedBar
                intervalRows
                reconciliationFooter
            }
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("Elapsed time accounting")
                .font(.headline)
            Spacer()
            Text(accounting.basis.rawValue)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(basisColor.opacity(0.16), in: Capsule())
                .foregroundStyle(basisColor)
                .accessibilityLabel("Timing basis: \(accounting.basis.rawValue)")
        }
    }

    private var metricsStrip: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 12)], alignment: .leading, spacing: 10) {
            RunMetric(
                "Client elapsed",
                accounting.clientElapsed.map(DurationFormat.display) ?? "Unavailable"
            )
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Client elapsed: \(accounting.clientElapsed.map(DurationFormat.display) ?? "Unavailable")")

            RunMetric(
                "Task span",
                accounting.taskSpan.map(DurationFormat.display) ?? "—"
            )
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Task span: \(accounting.taskSpan.map(DurationFormat.display) ?? "None")")

            RunMetric(
                "Cumulative task work",
                DurationFormat.display(accounting.cumulativeTaskWork)
            )
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Cumulative task work: \(DurationFormat.display(accounting.cumulativeTaskWork)). Separate from wall-clock elapsed time.")

            if let overlap = accounting.parallelOverlapSaved, overlap > ElapsedAccounting.significantThreshold {
                RunMetric("Parallel overlap", DurationFormat.display(overlap))
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Parallel overlap: \(DurationFormat.display(overlap))")
            }

            if accounting.unexplainedTotal > ElapsedAccounting.significantThreshold {
                RunMetric("Unexplained", DurationFormat.display(accounting.unexplainedTotal))
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Unexplained wall-clock time: \(DurationFormat.display(accounting.unexplainedTotal))")
            }
        }
    }

    private var workNote: some View {
        Text("Cumulative task work sums every task duration and can exceed task span or client elapsed time when tasks run in parallel. It is excluded from the wall-clock breakdown below.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var notesSection: some View {
        if let clientNote = accounting.missingClientBoundsNote {
            Label(clientNote, systemImage: "info.circle")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let boundaryNote = accounting.missingBoundariesNote {
            Label(boundaryNote, systemImage: "questionmark.circle")
                .font(.callout)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var stackedBar: some View {
        let total = accounting.wallClockTotal
        return GeometryReader { proxy in
            HStack(spacing: 1) {
                ForEach(accounting.intervals) { interval in
                    let fraction = total > 0 ? max(0, interval.duration / total) : 0
                    let width = max(fraction > 0 ? 2 : 0, (proxy.size.width - CGFloat(max(0, accounting.intervals.count - 1))) * CGFloat(fraction))
                    Rectangle()
                        .fill(intervalColor(interval))
                        .frame(width: width)
                        .help("\(interval.label): \(DurationFormat.display(interval.duration))")
                        .accessibilityLabel("\(interval.label), \(DurationFormat.display(interval.duration)), \(interval.isExplained ? "explained" : "unexplained")")
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
        }
        .frame(height: 18)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Proportional wall-clock breakdown totaling \(DurationFormat.display(total))")
    }

    private var intervalRows: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(accounting.intervals) { interval in
                HStack(alignment: .top, spacing: 10) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(intervalColor(interval))
                        .frame(width: 10, height: 10)
                        .padding(.top, 4)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(interval.label)
                                .font(.callout.weight(.medium))
                                .fixedSize(horizontal: false, vertical: true)
                            if !interval.isExplained {
                                Text("Unexplained")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(Color.orange.opacity(0.16), in: Capsule())
                                    .foregroundStyle(.orange)
                                    .fixedSize()
                            } else {
                                Text("Measured")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(Color.green.opacity(0.14), in: Capsule())
                                    .foregroundStyle(.green)
                                    .fixedSize()
                            }
                        }
                        Text(interval.note)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 8)

                    VStack(alignment: .trailing, spacing: 2) {
                        Text(DurationFormat.display(interval.duration))
                            .font(.callout.monospacedDigit().weight(.medium))
                        if let start = interval.startOffset {
                            Text("+\(DurationFormat.display(start))")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .fixedSize()
                }
                .padding(.vertical, 6)
                .accessibilityElement(children: .combine)

                if interval.id != accounting.intervals.last?.id {
                    Divider()
                }
            }
        }
    }

    private var reconciliationFooter: some View {
        VStack(alignment: .leading, spacing: 4) {
            Divider()
            HStack {
                Text(accounting.basis == .client ? "Wall-clock total (reconciled to client elapsed)" : "Observed task span total")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(DurationFormat.display(accounting.wallClockTotal))
                    .font(.callout.monospacedDigit().weight(.semibold))
            }
            if accounting.unexplainedTotal > ElapsedAccounting.significantThreshold {
                HStack {
                    Text("Unexplained wall-clock total")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Spacer()
                    Text(DurationFormat.display(accounting.unexplainedTotal))
                        .font(.caption.monospacedDigit().weight(.medium))
                        .foregroundStyle(.orange)
                }
            }
        }
    }

    private var basisColor: Color {
        switch accounting.basis {
        case .client: .blue
        case .span: .teal
        default: .secondary
        }
    }

    private func intervalColor(_ interval: ElapsedInterval) -> Color {
        switch interval.kind {
        case .settingsEvaluation: .indigo
        case .projectEvaluation: .purple
        case .activeTaskWork: .green
        case .beforeFirstTask: .blue
        case .unexplainedBeforeTasks: .orange
        case .taskGaps: .yellow
        case .afterLastTask: .orange.opacity(0.75)
        case .unexplainedOutsideTasks: .orange
        }
    }
}
