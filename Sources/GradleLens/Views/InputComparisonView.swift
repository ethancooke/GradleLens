import GradleLensCore
import SwiftUI

struct InputComparisonView: View {
    let comparison: InputComparison
    @State private var showUnchanged = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            pairSection
            historySection
        }
    }

    private var pairSection: some View {
        let pair = comparison.pairChanges
        return RunPanel {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label("Selected A/B pair · controlled properties & fingerprints", systemImage: "arrow.left.arrow.right")
                    .font(.headline)
                Spacer()
                Text(pair.coverage.rawValue)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(pair.coverage == .observed ? Color.secondary : Color.orange)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(.quaternary, in: Capsule())
                    .fixedSize()
            }

            if let message = pair.coverageMessage {
                Label {
                    Text(message).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "info.circle")
                        .foregroundStyle(.secondary)
                }
                .font(.callout)
            }

            let visibleProperties = showUnchanged ? pair.propertyDiffs : pair.changedProperties
            let visibleFiles = showUnchanged ? pair.fileDiffs : pair.changedFiles
            let hasUnchanged = !pair.unchangedProperties.isEmpty || !pair.unchangedFiles.isEmpty

            if pair.coverage == .observed && visibleProperties.isEmpty && visibleFiles.isEmpty {
                if pair.hasFullTraceSnapshots {
                    Text("No property or file fingerprint differences between Run A and Run B.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    Text("No property or build-script differences recorded between Run A and Run B.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Text("Unchanged property and script entries are omitted in this comparison summary.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if !visibleProperties.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Command-line properties (-P)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ForEach(visibleProperties) { prop in
                        propertyRow(prop)
                    }
                }
            }

            if !visibleFiles.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("File fingerprints")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ForEach(visibleFiles) { file in
                        fileRow(file)
                    }
                }
            }

            if hasUnchanged {
                let count = pair.unchangedProperties.count + pair.unchangedFiles.count
                Toggle(showUnchanged ? "Hide unchanged (\(count))" : "Show unchanged (\(count))", isOn: $showUnchanged)
                    .font(.callout)
                    .toggleStyle(.checkbox)
            }
        }
    }

    private var historySection: some View {
        let history = comparison.gradleExecutionHistory
        let highlightNote = history.isAdjacentPair == false
            || comparison.isReversedOrder
            || (history.hasReportedChanges && comparison.pairChanges.coverage == .observed && !comparison.pairChanges.hasObservedDifference)

        return RunPanel {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label("Gradle execution history · Run B vs prior execution", systemImage: "clock.arrow.circlepath")
                    .font(.headline)
                Spacer()
                if let adjacent = history.isAdjacentPair {
                    Text(adjacent ? "Adjacent runs" : "Non-adjacent pair")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(adjacent ? Color.secondary : Color.orange)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(.quaternary, in: Capsule())
                        .fixedSize()
                }
            }

            Label {
                Text(comparison.historyScopeNote)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: highlightNote ? "exclamationmark.triangle" : "info.circle")
                    .foregroundStyle(highlightNote ? Color.orange : Color.secondary)
            }
            .font(.callout)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                highlightNote ? Color.orange.opacity(0.08) : Color.secondary.opacity(0.07),
                in: RoundedRectangle(cornerRadius: 8)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(highlightNote ? Color.orange.opacity(0.25) : Color.secondary.opacity(0.18))
            )

            if !history.hasInputMetadata {
                Text("Gradle changed-input metadata was not recorded for Run B.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else if history.entries.isEmpty {
                Text("Gradle did not report any changed inputs for tasks in Run B.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                if !history.reportedInputNames.isEmpty {
                    Text("Reported inputs on Run B: \(history.reportedInputNames.joined(separator: ", "))")
                        .font(.callout.weight(.medium))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(history.entries) { entry in
                        Divider()
                        historyRow(entry)
                    }
                }
            }
        }
    }

    private func propertyRow(_ prop: PropertyDiff) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            statusBadge(prop.status.rawValue, emphasized: prop.status == .added || prop.status == .removed)
            Text(prop.displayName)
                .font(.body.monospaced())
                .textSelection(.enabled)
            if let line = prop.line {
                Text("line \(line)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .accessibilityElement(children: .combine)
    }

    private func fileRow(_ file: FileFingerprintDiff) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            statusBadge(file.status.rawValue, emphasized: file.status != .unchanged)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(file.path)
                        .font(.body.monospaced())
                        .textSelection(.enabled)
                    Text(file.category.rawValue)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
                        .fixedSize()
                }
                if let digestLine = digestDescription(file) {
                    Text(digestLine)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
            Spacer()
        }
        .accessibilityElement(children: .combine)
    }

    private func historyRow(_ entry: GradleExecutionHistoryEntry) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(entry.path)
                    .font(.body.monospaced())
                    .textSelection(.enabled)
                Spacer()
                if let previous = entry.previousOutcomeInPair {
                    Text("\(previous.displayName) → \(entry.outcome.displayName)")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                        .fixedSize()
                } else {
                    Text(entry.outcome.displayName)
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                        .fixedSize()
                }
            }
            if !entry.reasons.isEmpty {
                Text(entry.reasons.joined(separator: ", "))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !entry.changedInputs.isEmpty {
                Label("Changed input: \(entry.changedInputs.joined(separator: ", "))", systemImage: "doc.badge.gearshape")
                    .font(.caption)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func statusBadge(_ label: String, emphasized: Bool) -> some View {
        Text(label)
            .font(.caption.weight(.semibold))
            .foregroundStyle(emphasized ? Color.primary : Color.secondary)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(
                emphasized ? Color.accentColor.opacity(0.16) : Color.secondary.opacity(0.12),
                in: Capsule()
            )
            .fixedSize()
    }

    private func digestDescription(_ file: FileFingerprintDiff) -> String? {
        switch (file.baselineShortDigest, file.candidateShortDigest) {
        case let (.some(a), .some(b)) where a == b:
            "SHA-256 \(a)"
        case let (.some(a), .some(b)):
            "SHA-256 \(a) → \(b)"
        case let (nil, .some(b)):
            "SHA-256 \(b)"
        case let (.some(a), nil):
            "SHA-256 \(a)"
        case (nil, nil):
            nil
        }
    }
}
