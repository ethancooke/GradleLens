import GradleLensCore
import SwiftUI

struct TraceFindingsView: View {
    let findings: [TraceFinding]
    let project: String
    let reference: String
    var reuseByTask: [String: ReuseExplanation] = [:]
    @State private var expanded = false
    @State private var preview: ScriptPreview?

    var body: some View {
        if !findings.isEmpty {
            let ordered = orderedFindings
            let visible = Array(ordered.prefix(expanded ? ordered.count : 3))
            let roles: [TraceFinding.Role] = [.reportedInput, .coincidingOption, .buildScript]
            VStack(alignment: .leading, spacing: 12) {
                Label("Inputs and build scripts", systemImage: "doc.text.magnifyingglass").font(.headline)
                ForEach(roles, id: \.self) { role in
                    let group = visible.filter { $0.role == role }
                    if !group.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Label(roleTitle(role), systemImage: roleIcon(role))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(role == .reportedInput ? Color.primary : Color.secondary)
                            ForEach(Array(group.enumerated()), id: \.offset) { _, finding in
                                findingRow(finding)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(role == .reportedInput ? Color.accentColor.opacity(0.08) : Color.secondary.opacity(0.07),
                                    in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8)
                            .stroke(role == .reportedInput ? Color.accentColor.opacity(0.22) : Color.secondary.opacity(0.18)))
                    }
                }
                if ordered.count > 3 {
                    Button(expanded ? "Show fewer" : "Show all \(ordered.count) changes") { expanded.toggle() }.buttonStyle(.link)
                }
                if let option = findings.first(where: { $0.kind == .supplied && $0.frequency != nil }) {
                    Label("To test this lead, compare the same tasks with and without \(option.name) in a disposable checkout. Keep the other inputs fixed.", systemImage: "arrow.left.arrow.right")
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(12).background(.tint.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
            .sheet(item: $preview) { source in ScriptPreviewView(source: source, project: project) }
        }
    }

    private var orderedFindings: [TraceFinding] {
        let reported = findings.filter { $0.role == .reportedInput }
        let options = findings.filter { $0.role == .coincidingOption }
        let scripts = findings.filter { $0.role == .buildScript }
        return reported + options + scripts
    }

    @ViewBuilder private func findingRow(_ finding: TraceFinding) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(finding.name).fontWeight(.medium).textSelection(.enabled)
                    if let badge = attributionBadge(finding.attribution) {
                        Text(badge)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.quaternary, in: Capsule())
                            .fixedSize()
                    }
                }
                if let frequency = finding.frequency { Text(frequency).font(.callout.weight(.medium)) }
                Text(finding.explanation).foregroundStyle(.secondary).font(.callout)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                if finding.kind == .input {
                    let taskTransitions = finding.tasks.compactMap { path in
                        reuseByTask[path].map { (path, $0) }
                    }
                    if !taskTransitions.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(taskTransitions.prefix(3), id: \.0) { path, reuse in
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Text(path).font(.caption.monospaced()).textSelection(.enabled)
                                    Text(reuse.transitionLabel)
                                        .font(.caption.weight(.medium))
                                        .padding(.horizontal, 5).padding(.vertical, 1)
                                        .background(.quaternary, in: Capsule())
                                    Text(reuse.reasonSummary).font(.caption).foregroundStyle(.secondary)
                                }
                                .fixedSize(horizontal: false, vertical: true)
                            }
                            if taskTransitions.count > 3 {
                                Text("and \(taskTransitions.count - 3) more reused task changes")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                } else if finding.role == .coincidingOption {
                    Text(finding.attributionSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            if let script = finding.script, let line = finding.line {
                Button("View source") { preview = ScriptPreview(script: script, line: line) }
                    .help("Read the matching local file in memory")
            }
        }
    }

    private func roleTitle(_ role: TraceFinding.Role) -> String {
        switch role {
        case .reportedInput: "Reported task inputs (Gradle)"
        case .coincidingOption: "Coinciding command-line options"
        case .buildScript: "Build script changes"
        }
    }

    private func roleIcon(_ role: TraceFinding.Role) -> String {
        switch role {
        case .reportedInput: "checkmark.circle"
        case .coincidingOption: "terminal"
        case .buildScript: "doc.text"
        }
    }

    private func attributionBadge(_ attribution: TraceFinding.Attribution) -> String? {
        switch attribution {
        case .reportedTaskInput: "Reported by Gradle"
        case .coincidingNotReported: "Not reported as task input"
        case .coincidingMatchesReportedInputName: "Matches input name"
        case .coincidingInputNamesUnavailable: "Input names unavailable"
        case .scriptChange: nil
        }
    }

    private var note: String {
        var notes: [String] = []
        if findings.contains(where: { $0.kind == .input }) {
            notes.append("Gradle compares reported task inputs with its own execution history.")
        }
        if findings.contains(where: { $0.kind != .input }) {
            notes.append("Compared with \(reference). A command-line option or script change coinciding with a slower run does not by itself prove why a task lost reuse.")
        }
        return notes.joined(separator: " ")
    }
}

private struct ScriptPreview: Identifiable {
    let id = UUID()
    let script: BuildTrace.Script
    let line: Int
}

private struct ScriptPreviewView: View {
    let source: ScriptPreview
    let project: String
    @Environment(\.dismiss) private var dismiss
    @State private var lines = [String]()
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("\(source.script.file) · Line \(source.line)").font(.headline)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                Spacer()
            } else if lines.isEmpty {
                ProgressView()
            } else {
                Label("Local file matches the fingerprint recorded at build completion.", systemImage: "checkmark.circle")
                    .foregroundStyle(.secondary)
                ScrollView([.horizontal, .vertical]) {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { _, text in
                            Text(verbatim: text)
                                .foregroundStyle(text.hasPrefix("›") ? Color.accentColor : Color.primary)
                        }
                    }.textSelection(.enabled).font(.body.monospaced()).padding(12)
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
                Text("This preview stays in memory. Source can contain sensitive information.").font(.caption)
            }
        }.padding(20).frame(width: 720, height: 420)
        .task {
            do {
                let script = source.script
                let line = source.line
                let root = project
                lines = try await Task.detached { try script.verifiedLines(project: root, around: line) }.value
            } catch { self.error = error.localizedDescription }
        }
    }
}
