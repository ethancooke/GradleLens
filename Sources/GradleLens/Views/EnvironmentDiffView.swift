import GradleLensCore
import SwiftUI

struct EnvironmentDiffView: View {
    let comparison: EnvironmentComparison
    var baselineLabel = "Run A"
    var candidateLabel = "Run B"
    @State private var showUnchanged = false
    @State private var showMissing = false

    var body: some View {
        RunPanel {
            HStack(alignment: .firstTextBaseline) {
                Label("Environment comparison", systemImage: "cpu").font(.headline)
                Spacer()
                Text(comparison.coverageSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if comparison.hasConfirmedDifferences {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Observed differences · \(comparison.differences.count)", systemImage: "exclamationmark.triangle")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.orange)
                    ForEach(comparison.differences) { row in
                        differenceRow(row)
                    }
                }
            } else {
                Label(noDifferenceMessage, systemImage: "checkmark.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !comparison.unchanged.isEmpty {
                DisclosureGroup("Unchanged observed settings · \(comparison.unchanged.count)", isExpanded: $showUnchanged) {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(comparison.unchanged) { row in
                            LabeledContent(row.field.label) {
                                Text(row.candidateValue ?? "—")
                                    .font(.callout.monospacedDigit())
                                    .textSelection(.enabled)
                            }
                        }
                    }
                    .padding(.top, 6)
                }
                .font(.subheadline)
            }

            if hasMissingObservations {
                DisclosureGroup(missingDisclosureTitle, isExpanded: $showMissing) {
                    VStack(alignment: .leading, spacing: 8) {
                        if !comparison.partiallyObserved.isEmpty {
                            Text("Partially observed (not treated as a confirmed change)")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            ForEach(comparison.partiallyObserved) { row in
                                partialRow(row)
                            }
                        }
                        if !comparison.unobservedFields.isEmpty {
                            Text("Not observed in either run")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.top, comparison.partiallyObserved.isEmpty ? 0 : 4)
                            Text(comparison.unobservedFields.map(\.label).joined(separator: ", "))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.top, 6)
                }
                .font(.subheadline)
            }

            Text("Allowlisted settings only. Raw JVM arguments and environment variables are excluded.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var hasMissingObservations: Bool {
        !comparison.partiallyObserved.isEmpty || !comparison.unobservedFields.isEmpty
    }

    private var missingDisclosureTitle: String {
        let count = comparison.partiallyObserved.count + comparison.unobservedFields.count
        return "Unobserved or partial settings · \(count)"
    }

    private var noDifferenceMessage: String {
        if comparison.observedInBothCount == 0 {
            return "No environment fields were observed in both runs."
        }
        return "No confirmed differences among the \(comparison.observedInBothCount) fields observed in both runs."
    }

    private func differenceRow(_ row: EnvironmentDiffRow) -> some View {
        let before = row.baselineValue ?? "—"
        let after = row.candidateValue ?? "—"
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(row.field.label)
                .font(.callout.weight(.medium))
                .frame(minWidth: 150, alignment: .leading)
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                Text(before)
                    .foregroundStyle(.secondary)
                Image(systemName: "arrow.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(after)
                    .fontWeight(.semibold)
            }
            .font(.callout.monospacedDigit())
            .textSelection(.enabled)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.orange.opacity(0.24)))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(row.field.label) changed from \(before) in \(baselineLabel) to \(after) in \(candidateLabel)")
    }

    private func partialRow(_ row: EnvironmentDiffRow) -> some View {
        let detail: String
        switch row.status {
        case .unobservedOnBaseline:
            detail = "Not observed in \(baselineLabel) · \(candidateLabel): \(row.candidateValue ?? "—")"
        case .unobservedOnCandidate:
            detail = "\(baselineLabel): \(row.baselineValue ?? "—") · Not observed in \(candidateLabel)"
        default:
            detail = "—"
        }
        return LabeledContent(row.field.label) {
            Text(detail)
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(row.field.label). \(detail). Not a confirmed change.")
    }
}
