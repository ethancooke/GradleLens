import GradleLensCore
import SwiftUI

struct DependencyComparisonView: View {
    let comparison: DependencyComparison
    var baselineLabel = "Run A"
    var candidateLabel = "Run B"
    @State private var showUnobservedConfigurations = false

    var body: some View {
        RunPanel {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label("Dependency comparison", systemImage: "shippingbox")
                    .font(.headline)
                Spacer()
                Text(comparison.coverage.rawValue)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(comparison.coverage.isComparable ? Color.secondary : Color.orange)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(.quaternary, in: Capsule())
                    .fixedSize()
            }

            if !comparison.coverage.isComparable {
                coverageBanner
            } else {
                summaryMetrics

                if !comparison.coverageMessage.isEmpty {
                    Text(comparison.coverageMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                let changedConfigurations = comparison.configurations.filter {
                    $0.status == .compared && !$0.changes.isEmpty
                }
                let unchangedConfigurations = comparison.configurations.filter {
                    $0.status == .compared && $0.changes.isEmpty
                }
                let unobservedConfigurations = comparison.configurations.filter {
                    $0.status != .compared
                }

                if changedConfigurations.isEmpty {
                    Label(
                        "No dependency differences observed across compared configurations.",
                        systemImage: "checkmark.circle"
                    )
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(changedConfigurations) { config in
                        configurationSection(config)
                    }
                }

                if !unchangedConfigurations.isEmpty {
                    let paths = unchangedConfigurations.map(\.configurationPath).joined(separator: ", ")
                    Text("Unchanged compared configurations: \(paths)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !unobservedConfigurations.isEmpty {
                    DisclosureGroup(
                        "Configurations observed on only one side · \(unobservedConfigurations.count)",
                        isExpanded: $showUnobservedConfigurations
                    ) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("These configurations were resolved in only one run and are not counted as dependency additions or removals.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            ForEach(unobservedConfigurations) { config in
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text(config.configurationPath)
                                        .font(.callout.monospaced())
                                        .textSelection(.enabled)
                                    Spacer()
                                    Text(config.status == .onlyObservedInBaseline
                                        ? "Only in \(baselineLabel)"
                                        : "Only in \(candidateLabel)")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 7).padding(.vertical, 2)
                                        .background(.quaternary, in: Capsule())
                                        .fixedSize()
                                }
                                .accessibilityElement(children: .combine)
                            }
                        }
                        .padding(.top, 6)
                    }
                    .font(.subheadline)
                }
            }
        }
    }

    private var coverageBanner: some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                Text("Dependency diff unavailable")
                    .font(.subheadline.weight(.semibold))
                Text(comparison.coverageMessage)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } icon: {
            Image(systemName: "info.circle")
                .foregroundStyle(Color.orange)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.orange.opacity(0.24)))
        .accessibilityElement(children: .combine)
    }

    private var summaryMetrics: some View {
        HStack(spacing: 16) {
            RunMetric("Added", "\(comparison.addedCount)")
            RunMetric("Removed", "\(comparison.removedCount)")
            RunMetric("Version changed", "\(comparison.versionChangedCount)")
            if comparison.unobservedConfigurationCount > 0 {
                RunMetric("Unobserved configs", "\(comparison.unobservedConfigurationCount)")
            }
        }
    }

    private func configurationSection(_ config: ConfigurationGraphDiff) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(config.configurationPath)
                    .font(.subheadline.monospaced().weight(.semibold))
                    .textSelection(.enabled)
                Spacer()
                Text("\(config.changes.count) \(config.changes.count == 1 ? "change" : "changes")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(config.changes) { change in
                changeRow(change)
            }
        }
    }

    private func changeRow(_ change: DependencyChange) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(change.moduleID)
                    .font(.callout.monospaced().weight(.medium))
                    .textSelection(.enabled)
                badge(change.isDirect ? "Direct" : "Transitive", emphasized: change.isDirect)
                if change.newConflict {
                    badge("New conflict", tint: .orange)
                }
                Spacer(minLength: 8)
                versionSummary(change)
            }

            if let cause = change.introducedByDirectChange {
                Label("Introduced by \(cause)", systemImage: "arrow.turn.down.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !change.selectionReasons.isEmpty {
                Text("Reason: \(change.selectionReasons.joined(separator: ", "))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(rowTint(for: change.kind).opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(rowTint(for: change.kind).opacity(0.22)))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityDescription(for: change))
    }

    @ViewBuilder
    private func versionSummary(_ change: DependencyChange) -> some View {
        switch change.kind {
        case .versionChanged:
            HStack(spacing: 5) {
                Text(change.baselineVersion ?? "?")
                    .foregroundStyle(.secondary)
                Image(systemName: "arrow.right")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(change.candidateVersion ?? "?")
                    .fontWeight(.semibold)
            }
            .font(.callout.monospacedDigit())
            .textSelection(.enabled)
        case .added:
            Text(change.candidateVersion.map { "Added \($0)" } ?? "Added")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.green)
        case .removed:
            Text(change.baselineVersion.map { "Removed \($0)" } ?? "Removed")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.red)
        case .becameUnresolved:
            Text(change.candidateVersion.map { "Unresolved \($0)" } ?? "Unresolved")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.red)
        case .resolved:
            Text(change.candidateVersion.map { "Resolved \($0)" } ?? "Now resolved")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.green)
        }
    }

    private func badge(_ text: String, emphasized: Bool = false, tint: Color? = nil) -> some View {
        let color = tint ?? (emphasized ? Color.accentColor : Color.secondary)
        return Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(tint != nil ? color : (emphasized ? Color.primary : Color.secondary))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(color.opacity(tint != nil ? 0.16 : (emphasized ? 0.14 : 0.10)), in: Capsule())
            .fixedSize()
    }

    private func rowTint(for kind: DependencyChangeKind) -> Color {
        switch kind {
        case .added, .resolved: .green
        case .removed, .becameUnresolved: .red
        case .versionChanged: .orange
        }
    }

    private func accessibilityDescription(for change: DependencyChange) -> String {
        var parts: [String] = [
            change.moduleID,
            change.isDirect ? "direct dependency" : "transitive dependency",
            change.kind.rawValue
        ]
        switch change.kind {
        case .versionChanged:
            parts.append("from \(change.baselineVersion ?? "unknown") in \(baselineLabel) to \(change.candidateVersion ?? "unknown") in \(candidateLabel)")
        case .added, .resolved:
            if let v = change.candidateVersion { parts.append("version \(v)") }
        case .removed:
            if let v = change.baselineVersion { parts.append("version \(v)") }
        case .becameUnresolved:
            if let v = change.candidateVersion { parts.append("requested version \(v)") }
        }
        if change.newConflict {
            parts.append("new conflict")
        }
        if let cause = change.introducedByDirectChange {
            parts.append("introduced by \(cause)")
        }
        return parts.joined(separator: ", ")
    }
}
