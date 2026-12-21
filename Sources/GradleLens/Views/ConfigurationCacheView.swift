import GradleLensCore
import SwiftUI

struct ConfigurationCacheView: View {
    let diagnosis: ConfigurationCacheDiagnosis
    var comparison: ConfigurationCacheSequenceComparison?
    var baselineLabel = "Run A"
    var candidateLabel = "Run B"

    var body: some View {
        RunPanel {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Label("Configuration cache", systemImage: stateIcon)
                    .font(.headline)
                Spacer()
                stateBadge(diagnosis.state)
            }

            if diagnosis.state == .invalidated, let reason = diagnosis.invalidationReason {
                LabeledContent("Recorded reason", value: reason.rawValue)
                    .font(.callout.weight(.medium))
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Recorded invalidation reason: \(reason.rawValue)")
            }

            Text(diagnosis.explanation)
                .font(.callout)
                .foregroundStyle(explanationColor)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 16) {
                Label(diagnosis.evidenceSource.rawValue, systemImage: "doc.text.magnifyingglass")
                    .accessibilityLabel("Evidence source: \(diagnosis.evidenceSource.rawValue)")
                Label(diagnosis.coverage.rawValue, systemImage: coverageIcon)
                    .accessibilityLabel("Coverage: \(diagnosis.coverage.rawValue)")
                if !diagnosis.lineNumbers.isEmpty {
                    Text(lineReferenceSummary)
                        .monospacedDigit()
                        .accessibilityLabel("Console lines \(diagnosis.lineNumbers.map(String.init).joined(separator: ", "))")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            if let comparison {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text(baselineLabel)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        stateBadge(comparison.baseline.state)
                        Image(systemName: "arrow.right")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text(candidateLabel)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        stateBadge(comparison.candidate.state)
                        Spacer()
                        Text(comparison.transition.rawValue)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    Text(comparison.summary)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(
                    "\(baselineLabel) \(comparison.baseline.state.badgeLabel) to \(candidateLabel) \(comparison.candidate.state.badgeLabel). \(comparison.summary)"
                )
            }

            Text("Only allowlisted verdict and reason categories are shown. Property values, environment variables, and file paths are never retained.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var lineReferenceSummary: String {
        let joined = diagnosis.lineNumbers.map(String.init).joined(separator: ", ")
        return diagnosis.lineNumbers.count == 1 ? "Line \(joined)" : "Lines \(joined)"
    }

    private var stateIcon: String {
        switch diagnosis.state {
        case .reused: "arrow.triangle.2.circlepath"
        case .stored: "externaldrive.badge.plus"
        case .invalidated: "exclamationmark.triangle"
        case .enabled: "circle.dashed"
        case .disabled: "nosign"
        case .unknown: "questionmark.circle"
        }
    }

    private var coverageIcon: String {
        switch diagnosis.coverage {
        case .observed, .empty: "checkmark.circle"
        case .partial: "circle.lefthalf.filled"
        case .disabled: "minus.circle"
        case .missing: "circle.dotted"
        }
    }

    private var explanationColor: Color {
        switch diagnosis.state {
        case .invalidated: .primary
        case .reused, .stored: .primary
        case .enabled, .disabled, .unknown: .secondary
        }
    }

    private func stateBadge(_ state: ConfigurationCacheState) -> some View {
        let color = badgeColor(for: state)
        return Text(state.badgeLabel)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.16), in: Capsule())
            .foregroundStyle(color)
            .accessibilityLabel("Configuration cache state: \(state.rawValue)")
    }

    private func badgeColor(for state: ConfigurationCacheState) -> Color {
        switch state {
        case .reused: .green
        case .stored: .blue
        case .invalidated: .orange
        case .enabled: .teal
        case .disabled: .secondary
        case .unknown: .secondary
        }
    }
}
