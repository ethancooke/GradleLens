import GradleLensCore
import SwiftUI

struct CaptureHealthView: View {
    let viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var bytes: Int64?

    var body: some View {
        let status = viewModel.health
        VStack(spacing: 0) {
            HStack {
                Text("Capture health").font(.title2.bold())
                Spacer()
                Button("Check again") {
                    Task {
                        await viewModel.refresh()
                        bytes = await viewModel.storageBytes()
                    }
                }.disabled(viewModel.isIndexing)
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }.padding(18)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    RunPanel {
                        Label(status.state.rawValue, systemImage: status.needsAttention ? "exclamationmark.triangle" : "gearshape")
                            .font(.headline)
                        Text(status.guidance).fixedSize(horizontal: false, vertical: true)
                        if let action = status.recoveryAction {
                            recoveryButton(action)
                        }
                        if !viewModel.reviewMode, let helper = viewModel.captureStatus {
                            Text(helper.path).font(.caption.monospaced()).textSelection(.enabled)
                            if status.recoveryAction?.kind != .openSettings {
                                SettingsLink { Text("Open Settings…") }.buttonStyle(.link)
                            }
                        }
                        if let project = viewModel.selectedProject {
                            Text(project.rootPath).font(.caption.monospaced()).textSelection(.enabled)
                        }
                    }
                    RunPanel {
                        let compat = status.compatibility
                        Label("Runtime compatibility", systemImage: compatibilitySymbol(compat.status))
                            .font(.headline)
                            .foregroundStyle(compatibilityColor(compat.status))
                        LabeledContent("Status", value: compat.status.rawValue)
                        LabeledContent("Daemon JVM", value: compat.observedJVM ?? "Unknown")
                        LabeledContent("Required JVM", value: "Java \(compat.minimumJavaMajor)+")
                        Text(compat.title)
                            .font(.subheadline.weight(.semibold))
                        Text(compat.detail)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let action = compat.recoveryAction,
                           action != status.recoveryAction {
                            recoveryButton(action)
                        }
                    }
                    RunPanel {
                        Text("Recorded evidence").font(.headline)
                        if let last = status.latest {
                            let coverage = status.latestCoverage ?? RunCoverageSummary(record: last)
                            LabeledContent("Latest capture", value: last.startedAt.formatted())
                            LabeledContent("Report source", value: coverage.sourceLabel)
                            LabeledContent("Timing source", value: coverage.timingSourceLabel)
                            LabeledContent("Collector version", value: coverage.collectorVersionLabel)
                            LabeledContent("Gradle / JDK", value: "\(last.gradleVersion ?? "Unknown") / \(last.context.jdk ?? "Unknown")")
                            LabeledContent("Configuration cache option", value: last.context.flags.contains("configuration cache") ? "Active" : "Unconfirmed")
                            Text("Cache reuse cannot be verified from the option alone.").font(.caption).foregroundStyle(.secondary)
                            if let wrapper = status.wrapper, wrapper != last.gradleVersion {
                                Text("The current wrapper specifies \(wrapper). Check which Gradle version the IDE uses.").foregroundStyle(.orange)
                            }
                            if last.context.partial { Text("Latest capture is incomplete or conflicting. Check the original build output.").foregroundStyle(.orange) }
                            Divider()
                            LabeledContent("Latest coverage", value: coverage.compactSummary)
                                .font(.subheadline)
                            coverageGrid(coverage)
                            LabeledContent("Latest task-only report", value: status.lastTaskReport?.startedAt.formatted() ?? "None")
                            if status.state == .configured && status.lastTaskReport == nil {
                                Text("No task-only report yet. Run an ordinary build, then check again.").foregroundStyle(.secondary)
                            }
                        } else {
                            Text("No current-format captures. Existing HTML and legacy reports cannot confirm that the helper is working.")
                        }
                        if !status.tested {
                            Text("Compatibility unverified. The fixture covers Gradle 9.7.0, 9.7.1 and 9.8.2 on JDK 21. Test a single invocation first.")
                                .font(.callout).foregroundStyle(.secondary)
                        } else {
                            Text("This Gradle version and JDK major are covered by BuildLab. IDE compatibility depends on your setup.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    RunPanel {
                        Text("Local history").font(.headline)
                        LabeledContent("Partial captures", value: status.partialCount.formatted())
                        LabeledContent("Import and project list issues", value: status.issues.count.formatted())
                        ForEach(Array(status.issues.enumerated()), id: \.offset) { _, issue in
                            Text(issue).font(.caption).textSelection(.enabled)
                        }
                        LabeledContent("Index for all projects", value: viewModel.reviewMode ? "In memory" : bytes.map(ByteFormat.display) ?? "Unavailable")
                        Text("Project reports stay in .gradle/gradlelens/runs. The index size excludes original reports.").font(.caption).foregroundStyle(.secondary)
                    }
                }.padding(18)
            }
        }.frame(width: 540, height: 640)
        .task { bytes = await viewModel.storageBytes() }
    }

    private func compatibilitySymbol(_ status: RuntimeCompatibilityStatus) -> String {
        switch status {
        case .compatible: "checkmark.shield"
        case .incompatibleJVM, .helperDamaged: "exclamationmark.triangle"
        case .unknownJVM: "questionmark.circle"
        case .helperUnavailable, .excluded: "minus.circle"
        }
    }

    private func compatibilityColor(_ status: RuntimeCompatibilityStatus) -> Color {
        switch status {
        case .compatible: .green
        case .incompatibleJVM, .helperDamaged: .orange
        case .unknownJVM, .helperUnavailable, .excluded: .secondary
        }
    }

    @ViewBuilder private func recoveryButton(_ action: RecoveryAction) -> some View {
        switch action.kind {
        case .openSettings:
            if !viewModel.reviewMode {
                SettingsLink { Text("\(action.title)…") }.buttonStyle(.link)
            }
        case .manageProjects:
            Button("\(action.title)…") {
                dismiss()
                viewModel.showProjectManager = true
            }.buttonStyle(.link)
        case .captureRun:
            Button("\(action.title)…") {
                dismiss()
                viewModel.showCaptureOnboarding = true
            }.buttonStyle(.link)
        case .inspectOutput:
            Text(action.detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func coverageGrid(_ coverage: RunCoverageSummary) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 10)], alignment: .leading, spacing: 6) {
            ForEach(coverage.items) { item in
                HStack(spacing: 6) {
                    Text(item.domain.rawValue)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    EvidenceStateBadge(state: item.state)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(item.domain.rawValue): \(item.state.rawValue). \(item.note)")
            }
        }
    }
}

struct EvidenceStateBadge: View {
    let state: EvidenceState

    var body: some View {
        Label(state.rawValue, systemImage: symbol)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
            .foregroundStyle(color)
            .fixedSize()
    }

    private var symbol: String {
        switch state {
        case .observed: "checkmark.circle.fill"
        case .empty: "circle.dotted"
        case .partial: "exclamationmark.triangle.fill"
        case .disabled: "slash.circle"
        case .missing: "minus.circle"
        }
    }

    private var color: Color {
        switch state {
        case .observed: .green
        case .empty: .teal
        case .partial: .orange
        case .disabled: .secondary
        case .missing: .secondary
        }
    }
}
