import GradleLensCore
import Observation
import SwiftUI

@Observable
final class ConfigurationAttributionExpansionState {
    var expandedProjectIDs: Set<String> = []

    func isExpanded(_ id: String) -> Bool {
        expandedProjectIDs.contains(id)
    }

    func setExpanded(_ expanded: Bool, for id: String) {
        if expanded {
            expandedProjectIDs.insert(id)
        } else {
            expandedProjectIDs.remove(id)
        }
    }
}

struct ConfigurationAttributionView: View {
    let report: ConfigurationAttributionReport
    @State private var expansion = ConfigurationAttributionExpansionState()

    var body: some View {
        RunPanel {
            header
            coverageNotice
            if report.coverage.isObserved || report.coverage == .partial {
                summaryMetrics
                nestedAccountingNote
                if report.hasAnyOverlapOverflow {
                    overlapWarning
                }
                if !report.projects.isEmpty {
                    Divider()
                    projectList
                }
                if !report.topNestedContributors.isEmpty {
                    Divider()
                    nestedContributorsSection
                }
            }
            if !report.limitations.isEmpty {
                Divider()
                limitationsSection
            }
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Configuration attribution")
                .font(.headline)
            Spacer()
            Text(coverageBadgeText)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(coverageColor.opacity(0.16), in: Capsule())
                .foregroundStyle(coverageColor)
                .accessibilityLabel("Coverage: \(coverageBadgeText)")
        }
    }

    @ViewBuilder
    private var coverageNotice: some View {
        switch report.coverage {
        case .missing:
            Text("Missing — configuration cache reused or unrecorded. No configuration timings were captured for this run.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .disabled:
            Text("Configuration attribution was disabled for this run.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .empty:
            Text("Configuration callbacks ran and recorded zero project entries.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .partial:
            Text("Partial configuration timings were observed. Some phase or per-project intervals are unavailable.")
                .font(.callout)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        case .observed:
            EmptyView()
        }
    }

    private var summaryMetrics: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 150), spacing: 12)],
            alignment: .leading,
            spacing: 10
        ) {
            RunMetric(
                "Settings",
                report.settingsDuration.map(DurationFormat.display) ?? "—"
            )
            RunMetric(
                "Project evaluation envelope",
                report.totalProjectEvaluationDuration.map(DurationFormat.display) ?? "—"
            )
            RunMetric(
                "Summed project time",
                report.projects.isEmpty ? "—" : DurationFormat.display(report.summedProjectDuration)
            )
        }
    }

    private var nestedAccountingNote: some View {
        Text("Nested plugin, script, and lifecycle callback costs are included within their parent project's inclusive time and are never added on top of project totals.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var overlapWarning: some View {
        Label(
            "One or more projects reported overlapping child durations exceeding the parent wall-clock interval. Self time is clamped at 0ms to avoid inflating totals.",
            systemImage: "exclamationmark.triangle"
        )
        .font(.caption)
        .foregroundStyle(.orange)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var projectList: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Projects (slowest first)")
                .font(.subheadline.weight(.semibold))
            ForEach(report.slowestProjects) { project in
                if project.children.isEmpty {
                    projectRowHeader(project)
                        .padding(.vertical, 3)
                } else {
                    DisclosureGroup(
                        isExpanded: Binding(
                            get: { expansion.isExpanded(project.id) },
                            set: { expansion.setExpanded($0, for: project.id) }
                        )
                    ) {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(project.children) { child in
                                NestedConfigurationCostRow(node: child, depth: 1)
                            }
                        }
                        .padding(.top, 6)
                        .padding(.leading, 8)
                    } label: {
                        projectRowHeader(project)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    private func projectRowHeader(_ project: ConfigurationCostNode) -> some View {
        HStack(spacing: 10) {
            Text(project.name)
                .font(.system(.callout, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
            if project.hasOverlapOverflow {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .help("Direct children exceed measured project duration; self time clamped at 0ms.")
                    .accessibilityLabel("Overlap overflow detected")
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 1) {
                Text(DurationFormat.display(project.inclusiveDuration))
                    .font(.callout.monospacedDigit().weight(.medium))
                Text("self \(DurationFormat.display(project.selfDuration))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(project.name), inclusive \(DurationFormat.display(project.inclusiveDuration)), self \(DurationFormat.display(project.selfDuration))")
        }
    }

    private var nestedContributorsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Top nested contributors (included in project times)")
                .font(.subheadline.weight(.semibold))
            ForEach(report.topNestedContributors.prefix(6)) { item in
                HStack(spacing: 8) {
                    Text(item.node.kind.displayName)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(kindColor(item.node.kind))
                    Text("\(item.projectName) · \(item.node.name)")
                        .font(.caption.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Text(DurationFormat.display(item.node.inclusiveDuration))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var limitationsSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Measurement notes")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            ForEach(Array(report.limitations.enumerated()), id: \.offset) { _, note in
                Text("• \(note)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var coverageBadgeText: String {
        switch report.coverage {
        case .observed: "Observed"
        case .empty: "Observed empty"
        case .partial: "Partial"
        case .disabled: "Disabled"
        case .missing: "Missing"
        }
    }

    private var coverageColor: Color {
        switch report.coverage {
        case .observed: .green
        case .empty: .teal
        case .partial: .orange
        case .missing, .disabled: .secondary
        }
    }

    private func kindColor(_ kind: ConfigurationCostKind) -> Color {
        ConfigurationCostStyle.color(for: kind)
    }
}

private enum ConfigurationCostStyle {
    static func color(for kind: ConfigurationCostKind) -> Color {
        switch kind {
        case .settings: .indigo
        case .project: .blue
        case .plugin: .purple
        case .script: .teal
        case .callback: .orange
        }
    }
}

private struct NestedConfigurationCostRow: View {
    let node: ConfigurationCostNode
    let depth: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(node.kind.displayName)
                    .font(.caption2.weight(.medium))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(ConfigurationCostStyle.color(for: node.kind).opacity(0.14), in: Capsule())
                    .foregroundStyle(ConfigurationCostStyle.color(for: node.kind))
                Text(node.name)
                    .font(.caption.monospaced())
                    .lineLimit(2)
                    .textSelection(.enabled)
                if node.hasOverlapOverflow {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .accessibilityLabel("Overlap overflow detected")
                }
                Spacer()
                Text(DurationFormat.display(node.inclusiveDuration))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.leading, CGFloat(max(0, depth - 1)) * 12)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(node.kind.displayName): \(node.name), \(DurationFormat.display(node.inclusiveDuration)), nested inside parent project")

            ForEach(node.children) { grandchild in
                NestedConfigurationCostRow(node: grandchild, depth: depth + 1)
            }
        }
    }
}
