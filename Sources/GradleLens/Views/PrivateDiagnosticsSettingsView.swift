import GradleLensCore
import Observation
import SwiftUI

@Observable
final class PrivateDiagnosticsSettingsModel {
    var policy: PrivateDiagnosticsPolicy
    var previewInput: String
    var storedBytes: Int
    var showPurgeConfirmation = false
    var statusMessage: String?

    init(
        policy: PrivateDiagnosticsPolicy = .defaultOff,
        previewInput: String = PrivateDiagnosticsSettingsModel.sampleText,
        storedBytes: Int = 0
    ) {
        self.policy = policy
        self.previewInput = previewInput
        self.storedBytes = storedBytes
    }

    var preview: RedactionPreview {
        DiagnosticRedactor.preview(previewInput, maxBytes: policy.maxBytesPerEntry)
    }

    var sortedCategories: [RedactionCategory] {
        RedactionCategory.allCases.filter { preview.categoriesRedacted.contains($0) }
    }

    static let sampleText = """
        ./gradlew test -PapiToken=example_token_value --info
        Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJkZW1vIn0.signature_example
        Downloading https://user:pass@repo.example.com/maven?token=sample_query
        Source: /Users/developer/app/src/main/kotlin/Example.kt:42
        """
}

struct PrivateDiagnosticsSettingsView: View {
    @Bindable var model: PrivateDiagnosticsSettingsModel
    var onPurgeAll: (() async throws -> Void)?

    private static let retentionChoices: [(days: Int, label: String)] = [
        (0, "Session only"),
        (1, "1 day"),
        (7, "7 days"),
        (30, "30 days"),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                headerSection
                optInControlsPanel
                retentionAndLimitsPanel
                redactionPreviewPanel
                removalPanel
            }
            .padding(20)
        }
        .frame(minWidth: 540, minHeight: 560)
        .confirmationDialog(
            "Remove all stored private diagnostics?",
            isPresented: $model.showPurgeConfirmation,
            titleVisibility: .visible
        ) {
            Button("Remove all", role: .destructive) {
                purgeAll()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This deletes all redacted console output, assertion, and stack trace entries from the local diagnostics store. This cannot be undone.")
        }
    }

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Private diagnostics")
                .font(.title2.bold())
            Text("All diagnostic capture is off by default. Core failure navigation works without storing raw text. When you opt in, entries are redacted locally before storage, search indexing, or export.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var optInControlsPanel: some View {
        RunPanel {
            Text("Opt-in capture categories")
                .font(.headline)

            optInToggle(
                kind: .consoleOutput,
                isOn: $model.policy.captureConsoleOutput
            )
            Divider()
            optInToggle(
                kind: .assertion,
                isOn: $model.policy.captureAssertions
            )
            Divider()
            optInToggle(
                kind: .stackTrace,
                isOn: $model.policy.captureStackTraces
            )
            Divider()

            VStack(alignment: .leading, spacing: 4) {
                Toggle("Searchable line links", isOn: $model.policy.searchableLineLinksEnabled)
                    .disabled(!model.policy.anyEnabled)
                    .accessibilityHint(
                        model.policy.anyEnabled
                            ? "Indexes redacted lines by 1-based line number for local search."
                            : "Enable at least one diagnostic category before enabling searchable line links."
                    )
                Text(
                    model.policy.anyEnabled
                        ? "Built only from redacted text after capture. Raw input is never indexed."
                        : "Requires at least one diagnostic category above to be enabled."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }

    private func optInToggle(kind: DiagnosticKind, isOn: Binding<Bool>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(kind.displayName, isOn: isOn)
                .accessibilityHint(kind.disclosure)
            Text(kind.disclosure)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var retentionAndLimitsPanel: some View {
        RunPanel {
            Text("Retention and size limits")
                .font(.headline)

            Picker("Retention", selection: $model.policy.retentionDays) {
                ForEach(Self.retentionChoices, id: \.days) { choice in
                    Text(choice.label).tag(choice.days)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityLabel("Retention period for stored private diagnostics")

            LabeledContent("Per-entry limit", value: ByteFormat.display(Int64(model.policy.maxBytesPerEntry)))
                .font(.subheadline)
            LabeledContent("Total store limit", value: ByteFormat.display(Int64(model.policy.maxTotalBytes)))
                .font(.subheadline)
            LabeledContent("Currently stored", value: ByteFormat.display(Int64(model.storedBytes)))
                .font(.subheadline)

            Text(
                model.policy.isSessionOnly
                    ? "Session only keeps no entries past the current run. Entries are redacted before display."
                    : "Entries older than the retention window expire automatically on ingest. When the total store limit is reached, oldest entries are evicted."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var redactionPreviewPanel: some View {
        let preview = model.preview
        return RunPanel {
            HStack {
                Text("Redaction preview")
                    .font(.headline)
                Spacer()
                Text("\(preview.redactionCount) redacted")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Text("Paste sample text below to preview what GradleLens would store after deterministic redaction and truncation.")
                .font(.caption)
                .foregroundStyle(.secondary)

            TextEditor(text: $model.previewInput)
                .font(.body.monospaced())
                .frame(minHeight: 84, maxHeight: 140)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(.quaternary)
                )
                .accessibilityLabel("Sample diagnostic text input for redaction preview")

            HStack(spacing: 8) {
                Text("Stored bytes: \(ByteFormat.display(Int64(preview.storedBytes))) of \(ByteFormat.display(Int64(preview.originalBytes)))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                if preview.wasTruncated {
                    Text("Truncated to per-entry limit")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.14), in: Capsule())
                        .foregroundStyle(.orange)
                }
                Spacer()
            }

            if !model.sortedCategories.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(model.sortedCategories) { category in
                            Text(category.displayName)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.14), in: Capsule())
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Redacted categories: \(model.sortedCategories.map(\.displayName).joined(separator: ", "))")
            }

            Text(preview.redactedText.isEmpty ? "No text to preview." : preview.redactedText)
                .font(.body.monospaced())
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(.background, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
                .textSelection(.enabled)
                .accessibilityLabel("Redacted preview output")

            Text("Automated redaction catches known secret shapes and cannot guarantee removal of every sensitive string.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var removalPanel: some View {
        RunPanel {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Stored diagnostics")
                        .font(.headline)
                    Text("Remove all stored redacted entries at any time. Backups created outside GradleLens are not affected.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Remove all stored diagnostics", role: .destructive) {
                    model.showPurgeConfirmation = true
                }
                .disabled(onPurgeAll == nil && model.storedBytes == 0)
            }

            if let statusMessage = model.statusMessage {
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func purgeAll() {
        guard let onPurgeAll else {
            model.storedBytes = 0
            model.statusMessage = "Cleared in-memory preview state."
            return
        }
        Task {
            do {
                try await onPurgeAll()
                model.storedBytes = 0
                model.statusMessage = "All stored private diagnostics were removed."
            } catch {
                model.statusMessage = error.localizedDescription
            }
        }
    }
}
