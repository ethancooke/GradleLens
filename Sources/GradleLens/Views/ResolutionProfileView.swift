import GradleLensCore
import Observation
import SwiftUI

@Observable
final class ResolutionProfileUIState {
    var expandedPhases: Set<ResolutionPhase> = Set(ResolutionPhase.allCases)

    func isExpanded(_ phase: ResolutionPhase) -> Bool {
        expandedPhases.contains(phase)
    }

    func setExpanded(_ expanded: Bool, for phase: ResolutionPhase) {
        if expanded {
            expandedPhases.insert(phase)
        } else {
            expandedPhases.remove(phase)
        }
    }
}

struct ResolutionProfileView: View {
    let profile: ResolutionProfile
    let configurationEnvelope: TimeInterval?
    let taskExecutionEnvelope: TimeInterval?
    @State private var state = ResolutionProfileUIState()

    init(
        profile: ResolutionProfile,
        configurationEnvelope: TimeInterval? = nil,
        taskExecutionEnvelope: TimeInterval? = nil
    ) {
        self.profile = profile
        self.configurationEnvelope = configurationEnvelope
        self.taskExecutionEnvelope = taskExecutionEnvelope
    }

    private var reconciliation: PhaseReconciliation {
        profile.reconciliation(
            configurationEnvelope: configurationEnvelope,
            taskExecutionEnvelope: taskExecutionEnvelope
        )
    }

    var body: some View {
        RunPanel {
            header
            coverageNotice
            if profile.coverage.isObserved || profile.coverage == .partial {
                summaryMetrics
                reconciliationCallout
                if reconciliation.configurationResolutionClamped || reconciliation.executionResolutionClamped {
                    clampWarning
                }
                if !profile.entries.isEmpty {
                    Divider()
                    phaseGroups
                }
            }
            if !profile.limitations.isEmpty {
                Divider()
                limitationsSection
            }
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Resolution profile")
                    .font(.headline)
                if let source = profile.source, !source.isEmpty {
                    Text(source)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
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
        switch profile.coverage {
        case .missing:
            Text("Missing — no dependency resolution timings were captured for this run (for example, configuration-cache reuse or graphs captured without durations).")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .disabled:
            Text("Dependency resolution profiling was disabled for this run.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .empty:
            Text("Observed zero resolved configurations for this run.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .partial:
            Text("Partial resolution timings were observed. Some entries lack durations or phase classification.")
                .font(.callout)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        case .observed:
            EmptyView()
        }
    }

    private var summaryMetrics: some View {
        let rec = reconciliation
        return LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 155), spacing: 12)],
            alignment: .leading,
            spacing: 10
        ) {
            RunMetric(
                "Configuration-time",
                DurationFormat.display(profile.configurationTimeTotal)
            )
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Configuration-time resolution: \(DurationFormat.display(profile.configurationTimeTotal)). Nested inside project evaluation.")

            RunMetric(
                "Execution-time",
                DurationFormat.display(profile.executionTimeTotal)
            )
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Execution-time resolution: \(DurationFormat.display(profile.executionTimeTotal)). Nested inside task execution.")

            if !profile.unknownPhaseEntries.isEmpty {
                RunMetric(
                    "Unclassified phase",
                    DurationFormat.display(profile.unknownPhaseTotal)
                )
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Unclassified phase resolution: \(DurationFormat.display(profile.unknownPhaseTotal)).")
            }

            if let nonResConfig = rec.nonResolutionConfigurationDuration {
                RunMetric(
                    "Non-resolution config",
                    DurationFormat.display(nonResConfig)
                )
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Non-resolution configuration time: \(DurationFormat.display(nonResConfig)).")
            }
        }
    }

    private var reconciliationCallout: some View {
        let rec = reconciliation
        return VStack(alignment: .leading, spacing: 6) {
            Text(rec.doubleCountingPreventedNote)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if rec.configurationPhaseDuration != nil || rec.taskExecutionPhaseDuration != nil {
                HStack(spacing: 16) {
                    if let configTotal = rec.configurationPhaseDuration,
                       let nonResConfig = rec.nonResolutionConfigurationDuration {
                        Text("Config envelope: \(DurationFormat.display(configTotal)) (\(DurationFormat.display(rec.configurationResolutionDuration)) resolution + \(DurationFormat.display(nonResConfig)) other)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    if let taskTotal = rec.taskExecutionPhaseDuration,
                       let nonResTask = rec.nonResolutionTaskExecutionDuration {
                        Text("Task envelope: \(DurationFormat.display(taskTotal)) (\(DurationFormat.display(rec.executionResolutionDuration)) resolution + \(DurationFormat.display(nonResTask)) other)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.tertiary, in: RoundedRectangle(cornerRadius: 8))
    }

    private var clampWarning: some View {
        Label(
            "Measured resolution time exceeded its parent phase envelope (parallel resolution or clock rounding). Nested share is clamped to the parent envelope to prevent double counting.",
            systemImage: "exclamationmark.triangle"
        )
        .font(.caption)
        .foregroundStyle(.orange)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var phaseGroups: some View {
        VStack(alignment: .leading, spacing: 10) {
            phaseSection(.configuration, entries: profile.configurationEntries, subtotal: profile.configurationTimeTotal)
            phaseSection(.execution, entries: profile.executionEntries, subtotal: profile.executionTimeTotal)
            phaseSection(.unknown, entries: profile.unknownPhaseEntries, subtotal: profile.unknownPhaseTotal)
        }
    }

    @ViewBuilder
    private func phaseSection(_ phase: ResolutionPhase, entries: [ResolutionTimingEntry], subtotal: TimeInterval) -> some View {
        if !entries.isEmpty {
            DisclosureGroup(
                isExpanded: Binding(
                    get: { state.isExpanded(phase) },
                    set: { state.setExpanded($0, for: phase) }
                )
            ) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(entries) { entry in
                        resolutionRow(entry)
                        if entry.id != entries.last?.id {
                            Divider()
                        }
                    }
                }
                .padding(.top, 6)
            } label: {
                HStack(spacing: 8) {
                    Text(phaseTitle(phase))
                        .font(.subheadline.weight(.semibold))
                    Text("\(entries.count)")
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(phaseColor(phase).opacity(0.16), in: Capsule())
                        .foregroundStyle(phaseColor(phase))
                    Spacer()
                    Text(DurationFormat.display(subtotal))
                        .font(.callout.monospacedDigit().weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(phaseTitle(phase)), \(entries.count) configurations, \(DurationFormat.display(subtotal))")
            }
        }
    }

    private func resolutionRow(_ entry: ResolutionTimingEntry) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.configurationPath)
                    .font(.system(.callout, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                HStack(spacing: 8) {
                    Text(entry.modulePath)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let edgeCount = entry.edgeCount {
                        Text("\(edgeCount) edges")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Spacer()
            Text(DurationFormat.display(entry.duration))
                .font(.callout.monospacedDigit().weight(.medium))
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(entry.configurationPath), \(entry.phase.displayName), \(DurationFormat.display(entry.duration))\(entry.edgeCount.map { ", \($0) edges" } ?? "")")
    }

    private var limitationsSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Measurement notes")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            ForEach(Array(profile.limitations.enumerated()), id: \.offset) { _, note in
                Text("• \(note)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var coverageBadgeText: String {
        switch profile.coverage {
        case .observed: "Observed"
        case .empty: "Observed empty"
        case .partial: "Partial"
        case .disabled: "Disabled"
        case .missing: "Missing"
        }
    }

    private var coverageColor: Color {
        switch profile.coverage {
        case .observed: .green
        case .empty: .teal
        case .partial: .orange
        case .missing, .disabled: .secondary
        }
    }

    private func phaseTitle(_ phase: ResolutionPhase) -> String {
        switch phase {
        case .configuration: "Configuration-time resolution"
        case .execution: "Execution-time resolution"
        case .unknown: "Unclassified phase resolution"
        }
    }

    private func phaseColor(_ phase: ResolutionPhase) -> Color {
        switch phase {
        case .configuration: .purple
        case .execution: .blue
        case .unknown: .orange
        }
    }
}
