import GradleLensCore
import Observation
import SwiftUI

struct BuildTriggerBadge: View {
    let trigger: BuildTrigger

    var body: some View {
        Label(trigger.displayName, systemImage: symbolName)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(tintColor.opacity(0.15), in: Capsule())
            .foregroundStyle(tintColor)
            .accessibilityLabel("Build trigger: \(trigger.displayName)")
    }

    private var symbolName: String {
        switch trigger {
        case .cli: "terminal"
        case .ide: "hammer"
        case .ci: "server.rack"
        case .scheduled: "clock"
        case .unknown: "questionmark.circle"
        }
    }

    private var tintColor: Color {
        switch trigger {
        case .cli: .blue
        case .ide: .purple
        case .ci: .teal
        case .scheduled: .orange
        case .unknown: .secondary
        }
    }
}

@Observable
final class BuildContextDraftModel {
    var newTag = ""
    var selectedFieldKey = ""
    var newFieldValue = ""
    var errorMessage: String?

    init(policy: ApprovedCustomFieldPolicy) {
        self.selectedFieldKey = policy.approvedKeys.sorted().first ?? ""
    }
}

struct BuildContextView: View {
    let metadata: BuildContextMetadata
    var policy: ApprovedCustomFieldPolicy = .default
    var onAddTag: ((String) async throws -> Void)?
    var onRemoveTag: ((String) async throws -> Void)?
    var onSetTrigger: ((BuildTrigger) async throws -> Void)?
    var onSetCustomField: ((String, String) async throws -> Void)?
    var onRemoveCustomField: ((String) async throws -> Void)?

    @State private var draft: BuildContextDraftModel

    init(
        metadata: BuildContextMetadata,
        policy: ApprovedCustomFieldPolicy = .default,
        onAddTag: ((String) async throws -> Void)? = nil,
        onRemoveTag: ((String) async throws -> Void)? = nil,
        onSetTrigger: ((BuildTrigger) async throws -> Void)? = nil,
        onSetCustomField: ((String, String) async throws -> Void)? = nil,
        onRemoveCustomField: ((String) async throws -> Void)? = nil
    ) {
        self.metadata = metadata
        self.policy = policy
        self.onAddTag = onAddTag
        self.onRemoveTag = onRemoveTag
        self.onSetTrigger = onSetTrigger
        self.onSetCustomField = onSetCustomField
        self.onRemoveCustomField = onRemoveCustomField
        self._draft = State(initialValue: BuildContextDraftModel(policy: policy))
    }

    var body: some View {
        RunPanel {
            headerSection
            if let errorMessage = draft.errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .accessibilityLabel("Context error: \(errorMessage)")
            }
            Divider()
            tagsSection
            Divider()
            customFieldsSection
            Divider()
            privacyFooter
        }
    }

    private var headerSection: some View {
        HStack(alignment: .center, spacing: 10) {
            Text("Build context")
                .font(.headline)
            Spacer()
            if let onSetTrigger {
                Picker("Trigger", selection: Binding(
                    get: { metadata.trigger },
                    set: { next in
                        Task { await perform { try await onSetTrigger(next) } }
                    }
                )) {
                    ForEach(BuildTrigger.allCases) { item in
                        Text(item.displayName).tag(item)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: 160)
                .accessibilityLabel("Build trigger")
            }
            BuildTriggerBadge(trigger: metadata.trigger)
        }
    }

    private var tagsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Tags")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Text("\(metadata.tags.count)/\(BuildContextMetadata.maxTagCount)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("\(metadata.tags.count) of \(BuildContextMetadata.maxTagCount) tags")
            }

            if metadata.tags.isEmpty {
                Text("No local tags assigned.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 96), spacing: 6, alignment: .leading)],
                    alignment: .leading,
                    spacing: 6
                ) {
                    ForEach(metadata.tags, id: \.self) { tag in
                        tagChip(tag)
                    }
                }
            }

            if onAddTag != nil {
                HStack(spacing: 8) {
                    TextField("Add tag (e.g. ci-slow)", text: $draft.newTag)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { submitTag() }
                        .accessibilityLabel("New tag")
                    Button("Add") { submitTag() }
                        .disabled(draft.newTag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private func tagChip(_ tag: String) -> some View {
        HStack(spacing: 4) {
            Text(tag)
                .font(.caption.monospaced())
                .lineLimit(1)
                .truncationMode(.middle)
            if let onRemoveTag {
                Button {
                    Task { await perform { try await onRemoveTag(tag) } }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove tag \(tag)")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.quaternary, in: Capsule())
        .accessibilityElement(children: .contain)
    }

    private var customFieldsSection: some View {
        let sortedKeys = metadata.customFields.keys.sorted()
        let allowedKeys = policy.approvedKeys.sorted()
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Approved custom fields")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Text("\(sortedKeys.count)/\(BuildContextMetadata.maxCustomFieldCount)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("\(sortedKeys.count) of \(BuildContextMetadata.maxCustomFieldCount) custom fields")
            }

            if sortedKeys.isEmpty {
                Text("No approved custom fields recorded.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                    ForEach(sortedKeys, id: \.self) { key in
                        GridRow {
                            Text(key)
                                .font(.caption.monospaced().weight(.medium))
                                .foregroundStyle(.secondary)
                            Text(metadata.customFields[key] ?? "")
                                .font(.callout)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if let onRemoveCustomField {
                                Button {
                                    Task { await perform { try await onRemoveCustomField(key) } }
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Remove custom field \(key)")
                            }
                        }
                    }
                }
            }

            if onSetCustomField != nil, !allowedKeys.isEmpty {
                HStack(spacing: 8) {
                    Picker("Field", selection: $draft.selectedFieldKey) {
                        ForEach(allowedKeys, id: \.self) { key in
                            Text(key).tag(key)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 140)
                    .accessibilityLabel("Custom field key")

                    TextField("Value (max \(ApprovedCustomFieldPolicy.maxValueLength) chars)", text: $draft.newFieldValue)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { submitCustomField() }
                        .accessibilityLabel("Custom field value")

                    Button("Set") { submitCustomField() }
                        .disabled(
                            draft.selectedFieldKey.isEmpty
                                || draft.newFieldValue.trimmingCharacters(in: .whitespaces).isEmpty
                        )
                }
            }
        }
    }

    private var privacyFooter: some View {
        Text("Stored locally only. Unrecognized trigger labels remain Unknown. Keys matching credential patterns and values containing secrets or newlines are rejected.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func submitTag() {
        guard let onAddTag else { return }
        let candidate = draft.newTag
        Task {
            let succeeded = await perform { try await onAddTag(candidate) }
            if succeeded { draft.newTag = "" }
        }
    }

    private func submitCustomField() {
        guard let onSetCustomField else { return }
        let key = draft.selectedFieldKey
        let value = draft.newFieldValue
        Task {
            let succeeded = await perform { try await onSetCustomField(key, value) }
            if succeeded { draft.newFieldValue = "" }
        }
    }

    @discardableResult
    private func perform(_ action: () async throws -> Void) async -> Bool {
        do {
            try await action()
            draft.errorMessage = nil
            return true
        } catch {
            draft.errorMessage = error.localizedDescription
            return false
        }
    }
}

struct BuildContextFilterBar: View {
    @Binding var filter: BuildContextFilter
    let availableTags: [String]
    var approvedFieldKeys: [String] = ApprovedCustomFieldPolicy.defaultApprovedKeys.sorted()
    var showComparisonScope = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TextField("Search runs, tags, or fields", text: $filter.searchText)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Search runs, tags, or custom fields")

                Picker("Trigger", selection: $filter.trigger) {
                    Text("All triggers").tag(BuildTrigger?.none)
                    ForEach(BuildTrigger.allCases) { item in
                        Text(item.displayName).tag(BuildTrigger?.some(item))
                    }
                }
                .labelsHidden()
                .frame(width: 145)
                .accessibilityLabel("Filter by build trigger")

                if !approvedFieldKeys.isEmpty {
                    Picker("Field", selection: Binding(
                        get: { filter.customFieldKey ?? "" },
                        set: { filter.customFieldKey = $0.isEmpty ? nil : $0 }
                    )) {
                        Text("Any field").tag("")
                        ForEach(approvedFieldKeys, id: \.self) { key in
                            Text(key).tag(key)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 125)
                    .accessibilityLabel("Filter by custom field key")

                    TextField("Field value", text: Binding(
                        get: { filter.customFieldValue ?? "" },
                        set: { filter.customFieldValue = $0.isEmpty ? nil : $0 }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 130)
                    .accessibilityLabel("Filter by custom field value")
                }

                if showComparisonScope {
                    Toggle("Both sides", isOn: $filter.matchBothSides)
                        .toggleStyle(.checkbox)
                        .help("When enabled, comparisons must match the filter on both baseline and candidate runs.")
                }

                if !filter.isEmpty {
                    Button("Clear") {
                        filter = BuildContextFilter(matchBothSides: filter.matchBothSides)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Clear context filters")
                }
            }

            if !availableTags.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Text("Tags:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ForEach(availableTags, id: \.self) { tag in
                            let selected = filter.requiredTags.contains(tag)
                            Button {
                                if selected {
                                    filter.requiredTags.remove(tag)
                                } else {
                                    filter.requiredTags.insert(tag)
                                }
                            } label: {
                                Text(tag)
                                    .font(.caption.monospaced())
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(
                                        selected ? Color.accentColor.opacity(0.22) : Color.secondary.opacity(0.12),
                                        in: Capsule()
                                    )
                                    .overlay(
                                        Capsule().stroke(
                                            selected ? Color.accentColor : Color.clear,
                                            lineWidth: 1
                                        )
                                    )
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Filter tag \(tag)")
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                }
            }
        }
    }
}
