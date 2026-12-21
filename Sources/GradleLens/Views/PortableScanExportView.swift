import AppKit
import GradleLensCore
import Observation
import SwiftUI
import UniformTypeIdentifiers

@Observable
final class PortableScanExportModel {
    private enum Source {
        case single(run: BuildDetail, tags: [String], trigger: String?)
        case comparison(
            baseline: BuildDetail,
            candidate: BuildDetail,
            baselineTags: [String],
            candidateTags: [String],
            baselineTrigger: String?,
            candidateTrigger: String?
        )
    }

    private let exporter: PortableScanExporter
    private let source: Source
    private let projectName: String?

    var selection: PortableScanSelection {
        didSet { refreshPreview() }
    }
    private(set) var preview: PortableScanExportPreview?
    var previewError: String?
    var exportError: String?
    var statusMessage: String?

    init(
        run: BuildDetail,
        projectName: String? = nil,
        tags: [String] = [],
        trigger: String? = nil,
        selection: PortableScanSelection = .defaultSanitized,
        exporter: PortableScanExporter = PortableScanExporter()
    ) {
        self.exporter = exporter
        self.source = .single(run: run, tags: tags, trigger: trigger)
        self.projectName = projectName
        self.selection = selection
        refreshPreview()
    }

    init(
        baseline: BuildDetail,
        candidate: BuildDetail,
        projectName: String? = nil,
        baselineTags: [String] = [],
        candidateTags: [String] = [],
        baselineTrigger: String? = nil,
        candidateTrigger: String? = nil,
        selection: PortableScanSelection = .defaultSanitized,
        exporter: PortableScanExporter = PortableScanExporter()
    ) {
        self.exporter = exporter
        self.source = .comparison(
            baseline: baseline,
            candidate: candidate,
            baselineTags: baselineTags,
            candidateTags: candidateTags,
            baselineTrigger: baselineTrigger,
            candidateTrigger: candidateTrigger
        )
        self.projectName = projectName
        self.selection = selection
        refreshPreview()
    }

    var isDefaultSelection: Bool {
        selection == .defaultSanitized
    }

    var canExport: Bool {
        guard let preview else { return false }
        return !preview.exceedsMaxSize
    }

    func resetToSanitizedDefaults() {
        selection = .defaultSanitized
        exportError = nil
        statusMessage = nil
    }

    func refreshPreview() {
        exportError = nil
        do {
            switch source {
            case .single(let run, let tags, let trigger):
                preview = try exporter.preview(
                    run: run,
                    projectName: projectName,
                    tags: tags,
                    trigger: trigger,
                    selection: selection
                )
            case .comparison(let baseline, let candidate, let baselineTags, let candidateTags, let baselineTrigger, let candidateTrigger):
                preview = try exporter.preview(
                    baseline: baseline,
                    candidate: candidate,
                    projectName: projectName,
                    baselineTags: baselineTags,
                    candidateTags: candidateTags,
                    baselineTrigger: baselineTrigger,
                    candidateTrigger: candidateTrigger,
                    selection: selection
                )
            }
            previewError = nil
        } catch {
            preview = nil
            previewError = error.localizedDescription
        }
    }

    func makeExportPayload() -> (data: Data, filename: String)? {
        guard let preview else { return nil }
        do {
            let data = try exporter.exportData(from: preview)
            exportError = nil
            return (data, preview.suggestedFilename)
        } catch {
            exportError = error.localizedDescription
            return nil
        }
    }

    func exportWithSavePanel() {
        guard let preview else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = preview.suggestedFilename
        panel.canCreateDirectories = true
        panel.title = "Export portable scan"
        panel.message = "Choose where to save the sanitized portable scan JSON bundle."

        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try exporter.exportFile(from: preview, to: url, overwrite: true)
            exportError = nil
            statusMessage = "Exported \(ByteFormat.display(Int64(preview.estimatedBytes))) to \(url.lastPathComponent)."
        } catch {
            exportError = error.localizedDescription
        }
    }
}

struct PortableScanExportView: View {
    @Bindable var model: PortableScanExportModel
    var onExport: ((Data, String) -> Void)?
    var onCancel: (() -> Void)?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                headerSection
                privacyNoticePanel
                selectionPanel
                previewPanel
                actionBar
            }
            .padding(20)
        }
        .frame(minWidth: 580, minHeight: 620)
    }

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Export portable scan")
                .font(.title2.bold())
            Text("Review exactly what will leave your local history store before saving a self-contained JSON bundle that opens on another Mac without the original checkout.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var privacyNoticePanel: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "lock.shield.fill")
                .font(.title3)
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("Private diagnostics and local paths are always excluded")
                    .font(.subheadline.weight(.semibold))
                Text("Console output, test assertions, stack traces, user home paths, and local scan or profile file paths are stripped automatically before export.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.accentColor.opacity(0.25)))
        .accessibilityElement(children: .combine)
    }

    private var selectionPanel: some View {
        RunPanel {
            HStack {
                Text("Included data")
                    .font(.headline)
                Spacer()
                if !model.isDefaultSelection {
                    Button("Reset to sanitized defaults") {
                        model.resetToSanitizedDefaults()
                    }
                    .font(.caption)
                }
            }

            selectionToggle(
                title: "Task timings & outcomes",
                detail: "Task paths, durations, cache results, and allowlisted execution reasons. Required to reproduce task diffs and cache flips.",
                isOn: $model.selection.includeTaskTimings
            )
            Divider()
            selectionToggle(
                title: "Test metadata",
                detail: "Task, suite, class, method names, attempt counts, outcomes, and durations without assertion text or stack traces.",
                isOn: $model.selection.includeTestMetadata
            )
            Divider()
            selectionToggle(
                title: "Context tags",
                detail: "Local tags and build trigger labels attached to the exported run.",
                isOn: $model.selection.includeContextTags
            )
            Divider()
            selectionToggle(
                title: "Input & script trace",
                detail: "Omitted by default. Filtered project property names, relative script paths, and whole-file fingerprints.",
                isOn: $model.selection.includeTraceMetadata
            )
            Divider()
            selectionToggle(
                title: "Dependency graphs",
                detail: "Omitted by default. Resolved module coordinates and selection reasons; can noticeably increase bundle size.",
                isOn: $model.selection.includeDependencyGraphs
            )
            Divider()
            selectionToggle(
                title: "Git branch & commit",
                detail: "Omitted by default. Branch names and commit revisions can reveal internal feature or release names.",
                isOn: $model.selection.includeGitMetadata
            )
        }
    }

    private func selectionToggle(title: String, detail: String, isOn: Binding<Bool>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Toggle(title, isOn: isOn)
                .accessibilityHint(detail)
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var previewPanel: some View {
        RunPanel {
            HStack(alignment: .firstTextBaseline) {
                Text("What will leave this Mac")
                    .font(.headline)
                Spacer()
                if let preview = model.preview {
                    Text(sizeBadgeText(for: preview))
                        .font(.caption.monospacedDigit().weight(.medium))
                        .foregroundStyle(preview.exceedsMaxSize ? .red : .secondary)
                        .accessibilityLabel("Estimated export size \(ByteFormat.display(Int64(preview.estimatedBytes)))")
                }
            }

            if let previewError = model.previewError {
                Label(previewError, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
            } else if let preview = model.preview {
                HStack(spacing: 12) {
                    Text(preview.kind == .comparison ? "Comparison bundle" : "Single run bundle")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.quaternary, in: Capsule())
                    Text(preview.runCount == 1 ? "1 run" : "\(preview.runCount) runs")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("Schema v\(preview.bundle.schemaVersion)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                if preview.exceedsMaxSize {
                    Label(
                        "Bundle exceeds the \(ByteFormat.display(Int64(PortableScanBundle.maxByteSize))) limit. Deselect optional sections to reduce size before exporting.",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 8) {
                    ForEach(preview.items) { item in
                        previewItemRow(item)
                    }
                }

                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    Text("Redactions applied")
                        .font(.subheadline.weight(.semibold))
                    ForEach(preview.redactionsApplied, id: \.self) { note in
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "shield.lefthalf.filled")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.top, 2)
                                .accessibilityHidden(true)
                            Text(note)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
    }

    private func previewItemRow(_ item: PortableScanPreviewItem) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: item.included ? "checkmark.circle.fill" : "minus.circle")
                .foregroundStyle(item.included ? Color.green : Color.secondary)
                .padding(.top, 1)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.category)
                        .font(.subheadline.weight(.medium))
                    Text(item.included ? "Included" : (item.id == "private-diagnostics" ? "Excluded" : "Omitted"))
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(
                            (item.included ? Color.green : Color.secondary).opacity(0.14),
                            in: Capsule()
                        )
                        .foregroundStyle(item.included ? Color.green : Color.secondary)
                }
                Text(item.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.category), \(item.included ? "included" : "omitted"), \(item.detail)")
    }

    private var actionBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let exportError = model.exportError {
                Label(exportError, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let statusMessage = model.statusMessage {
                Label(statusMessage, systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if let onCancel {
                    Button("Cancel", action: onCancel)
                        .keyboardShortcut(.cancelAction)
                }
                Spacer()
                Button {
                    triggerExport()
                } label: {
                    Label("Export JSON…", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.borderedProminent)
                .disabled(!model.canExport)
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func triggerExport() {
        if let onExport {
            guard let payload = model.makeExportPayload() else { return }
            onExport(payload.data, payload.filename)
            model.statusMessage = "Prepared \(payload.filename) (\(ByteFormat.display(Int64(payload.data.count))))."
        } else {
            model.exportWithSavePanel()
        }
    }

    private func sizeBadgeText(for preview: PortableScanExportPreview) -> String {
        let formatted = ByteFormat.display(Int64(preview.estimatedBytes))
        let limit = ByteFormat.display(Int64(PortableScanBundle.maxByteSize))
        return preview.exceedsMaxSize ? "\(formatted) / \(limit) max" : formatted
    }
}
