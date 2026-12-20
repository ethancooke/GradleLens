import GradleLensCore
import SwiftUI

struct TraceFindingsView: View {
    let findings: [TraceFinding]
    let project: String
    let reference: String
    @State private var expanded = false
    @State private var preview: ScriptPreview?

    var body: some View {
        if !findings.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Label("Inputs and build scripts", systemImage: "doc.text.magnifyingglass").font(.headline)
                ForEach(Array(findings.prefix(expanded ? findings.count : 3).enumerated()), id: \.offset) { _, finding in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(finding.name).fontWeight(.medium).textSelection(.enabled)
                            if let frequency = finding.frequency { Text(frequency).font(.callout.weight(.medium)) }
                            Text(finding.explanation).foregroundStyle(.secondary).font(.callout)
                                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        }
                        Spacer()
                        if let script = finding.script, let line = finding.line {
                            Button("View source") { preview = ScriptPreview(script: script, line: line) }
                                .help("Read the matching local file in memory")
                        }
                    }
                }
                if findings.count > 3 {
                    Button(expanded ? "Show fewer" : "Show all \(findings.count) changes") { expanded.toggle() }.buttonStyle(.link)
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

    private var note: String {
        var notes: [String] = []
        if findings.contains(where: { $0.kind != .input }) {
            notes.append("Compared with \(reference). Check the script to confirm how each option affects the build.")
        }
        if findings.contains(where: { $0.kind == .input }) {
            notes.append("Gradle compares inputs with its own execution history.")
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
