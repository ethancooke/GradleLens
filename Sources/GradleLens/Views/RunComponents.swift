import GradleLensCore
import SwiftUI

struct RunPanel<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .frame(maxWidth: .infinity, alignment: .leading).padding(16)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(.quaternary))
    }
}

struct RunMetric: View {
    let title: String
    let value: String

    init(_ title: String, _ value: String) {
        self.title = title
        self.value = value
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.monospacedDigit().weight(.medium)).fixedSize()
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct TaskInspector: View {
    let viewModel: AppViewModel
    let task: ProfileTask
    let record: BuildRecord
    @State private var samples: [TaskSample] = []
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(task.path).font(.headline.monospaced()).textSelection(.enabled)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            HStack {
                TaskResultBadge(result: task.result)
                Text(DurationFormat.display(task.duration))
                if let offset = task.startOffset { Text("Start +\(DurationFormat.display(offset))") }
            }
            if let detail = task.explanation { Text(detail) }
            if let names = task.changedInputs, !names.isEmpty {
                Text("Gradle reported changed inputs · " + names.joined(separator: ", ")).textSelection(.enabled)
            }
            if let incremental = task.incremental, task.result == .executed {
                Text(incremental ? "Incremental execution" : "Non-incremental execution").foregroundStyle(.secondary)
            }
            Divider()
            Text("Recent runs with the same requested tasks").font(.headline)
            Text("Includes different flags and outcomes.").font(.caption).foregroundStyle(.secondary)
            if let error { Text(error) }
            List(samples) { sample in
                HStack {
                    Text(sample.date.runTimestamp)
                    if sample.id == record.id { Text("Selected").foregroundStyle(.secondary) }
                    Spacer()
                    Text(DurationFormat.display(sample.duration)).monospacedDigit()
                    TaskResultBadge(result: sample.result)
                }
            }
        }
        .padding(20).frame(width: 580, height: 440)
        .task {
            do { samples = try await viewModel.taskHistory(task.path, run: record) }
            catch { self.error = error.localizedDescription }
        }
    }
}

extension ProfileTask {
    var explanation: String? {
        switch result {
        case .fromCache: "Gradle restored outputs from a build cache. The cache location is unknown."
        case .upToDate: "Gradle determined that the existing outputs were up to date."
        case .noSource: "Gradle found no source files for this task."
        case .skipped: "Gradle skipped this task."
        case .failed: "The task failed. Check the terminal output for the full error."
        default: reasons.isEmpty ? nil : reasons.joined(separator: " · ")
        }
    }
}

struct SupportingEvidenceView: View {
    let evidence: SupportingEvidence
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(evidence.title).font(.headline)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            Text("Selected file only. GradleLens cannot confirm the run and will not store this file or change its verdict.")
                .foregroundStyle(.secondary)
            if let failure = evidence.dependencyFailure {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Dependency resolution failed", systemImage: "exclamationmark.triangle").font(.headline)
                    if let line = failure.missingModuleLine {
                        Text("Gradle couldn’t find a module. Check the name and version on line \(line) of the original log, then review the repositories listed below it.")
                    } else {
                        Text("Check the configuration on line \(failure.line) of the original log and the causes that follow.")
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            if let cache = evidence.configurationCache {
                VStack(alignment: .leading, spacing: 4) {
                    LabeledContent("Configuration cache", value: cache.outcome?.rawValue ?? "Unconfirmed")
                        .font(.headline)
                    if cache.conflicting {
                        Text("Multiple cache decisions appear in this log. Check the original messages.")
                    } else if let reason = cache.reason {
                        Text(reason.rawValue)
                    } else if cache.outcome == .reused {
                        Text("Gradle reused the configuration. Tasks can still run when their inputs change.")
                    } else if cache.outcome == .stored {
                        Text("Gradle saved a configuration. GradleLens couldn’t identify why it was recalculated.")
                    } else {
                        Text("No recognized configuration cache result in this log.")
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            if let report = evidence.tests {
                JUnitResultsView(report: report)
            } else {
                List(Array(evidence.lines.enumerated()), id: \.offset) { _, text in
                    Text(text).font(.body.monospaced()).textSelection(.enabled)
                }
                Text("Showing up to 80 matching lines.").font(.caption).foregroundStyle(.secondary)
            }
        }.padding(20).frame(width: evidence.tests == nil ? 540 : 680, height: evidence.tests == nil ? 450 : 510)
    }
}

extension Date {
    var runTimestamp: String {
        formatted(.dateTime.month(.abbreviated).day().year().hour().minute().second().secondFraction(.fractional(3)))
    }
}
