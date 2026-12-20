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
                        if !viewModel.reviewMode, let helper = viewModel.captureStatus {
                            Text(helper.path).font(.caption.monospaced()).textSelection(.enabled)
                            SettingsLink { Text("Open Settings…") }.buttonStyle(.link)
                        }
                        if let project = viewModel.selectedProject {
                            Text(project.rootPath).font(.caption.monospaced()).textSelection(.enabled)
                        }
                    }
                    RunPanel {
                        Text("Recorded evidence").font(.headline)
                        if let last = status.latest {
                            LabeledContent("Latest capture", value: last.startedAt.formatted())
                            LabeledContent("Measurement", value: last.context.basis.rawValue)
                            LabeledContent("Gradle / JDK", value: "\(last.gradleVersion ?? "Unknown") / \(last.context.jdk ?? "Unknown")")
                            LabeledContent("Configuration cache option", value: last.context.flags.contains("configuration cache") ? "Active" : "Unconfirmed")
                            Text("Cache reuse cannot be verified from the option alone.").font(.caption).foregroundStyle(.secondary)
                            if let wrapper = status.wrapper, wrapper != last.gradleVersion {
                                Text("The current wrapper specifies \(wrapper). Check which Gradle version the IDE uses.").foregroundStyle(.orange)
                            }
                            if last.context.partial { Text("Latest capture is incomplete or conflicting. Check the original build output.").foregroundStyle(.orange) }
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
        }.frame(width: 540, height: 560)
        .task { bytes = await viewModel.storageBytes() }
    }
}
