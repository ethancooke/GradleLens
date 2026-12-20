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
            Text("Selected file only · up to 80 entries. GradleLens cannot confirm the run and will not store this file or change its verdict.")
                .foregroundStyle(.secondary)
            List(Array(evidence.lines.enumerated()), id: \.offset) { _, text in
                Text(text).font(.body.monospaced()).textSelection(.enabled)
            }
        }.padding(20).frame(width: 540, height: 370)
    }
}

extension Date {
    var runTimestamp: String {
        formatted(.dateTime.month(.abbreviated).day().year().hour().minute().second().secondFraction(.fractional(3)))
    }
}
