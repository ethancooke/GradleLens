import GradleLensCore
import SwiftUI

struct FailureGroupsView: View {
    let groups: [FailureGroup]
    var onOpenRun: ((UUID) -> Void)?
    var onCompareWithSuccess: ((UUID, UUID) -> Void)?

    @State private var selectedCategory: FailureCategory?

    private var filteredGroups: [FailureGroup] {
        guard let selectedCategory else { return groups }
        return groups.filter { $0.signature.category == selectedCategory }
    }

    private var countsByCategory: [FailureCategory: Int] {
        Dictionary(grouping: groups, by: { $0.signature.category }).mapValues(\.count)
    }

    var body: some View {
        RunPanel {
            HStack(alignment: .firstTextBaseline) {
                Label("Failure groups", systemImage: "exclamationmark.triangle")
                    .font(.headline)
                Spacer()
                Text("\(filteredGroups.count) \(filteredGroups.count == 1 ? "group" : "groups")")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if groups.isEmpty {
                Text("No failed runs recorded in this view.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                categoryFilterBar

                if filteredGroups.isEmpty, let selectedCategory {
                    HStack(spacing: 10) {
                        Text("No \(selectedCategory.displayName.lowercased()) groups match this filter.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Button("Show all") {
                            self.selectedCategory = nil
                        }
                        .buttonStyle(.link)
                    }
                    .padding(.vertical, 4)
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(filteredGroups) { group in
                            groupRow(group)
                            if group.id != filteredGroups.last?.id {
                                Divider()
                            }
                        }
                    }
                }
            }
        }
    }

    private var categoryFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                filterChip(title: "All", count: groups.count, isSelected: selectedCategory == nil) {
                    selectedCategory = nil
                }
                ForEach(FailureCategory.allCases) { category in
                    filterChip(
                        title: category.shortName,
                        count: countsByCategory[category] ?? 0,
                        isSelected: selectedCategory == category
                    ) {
                        selectedCategory = category
                    }
                }
            }
            .padding(.vertical, 2)
        }
        .accessibilityLabel("Filter failure groups by category")
    }

    private func filterChip(
        title: String,
        count: Int,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title)
                Text("\(count)")
                    .font(.caption2.monospacedDigit().weight(.medium))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
            }
            .font(.caption.weight(isSelected ? .semibold : .regular))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                isSelected ? Color.accentColor.opacity(0.16) : Color.secondary.opacity(0.1),
                in: Capsule()
            )
            .overlay(
                Capsule().stroke(isSelected ? Color.accentColor.opacity(0.5) : Color.clear, lineWidth: 1)
            )
            .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityLabel("\(title), \(count) \(count == 1 ? "group" : "groups")")
    }

    private func groupRow(_ group: FailureGroup) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                categoryBadge(group.signature.category)
                Text(group.signature.title)
                    .font(.callout.weight(.semibold))
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Spacer(minLength: 8)
                Text("\(group.occurrenceCount)×")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Color.red.opacity(0.14), in: Capsule())
                    .foregroundStyle(Color.red)
                    .accessibilityLabel("Occurred \(group.occurrenceCount) \(group.occurrenceCount == 1 ? "time" : "times")")
            }

            if let location = group.signature.location {
                Label(location.displayText, systemImage: "doc.text")
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }

            HStack(spacing: 12) {
                if group.occurrenceCount == 1 {
                    Text("Seen \(group.lastSeen.runTimestamp)")
                } else {
                    Text("First seen \(group.firstSeen.runTimestamp)")
                    Text("Last seen \(group.lastSeen.runTimestamp)")
                }
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)

            Text(group.comparisonNote)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if onOpenRun != nil || (group.lastMatchingSuccess != nil && onCompareWithSuccess != nil) {
                HStack(spacing: 8) {
                    if let onOpenRun {
                        Button("Open latest failure") {
                            onOpenRun(group.latestRunID)
                        }
                        .controlSize(.small)
                    }
                    if let success = group.lastMatchingSuccess, let onCompareWithSuccess {
                        Button("Compare with last success") {
                            onCompareWithSuccess(group.latestRunID, success.id)
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .contain)
    }

    private func categoryBadge(_ category: FailureCategory) -> some View {
        let style = categoryStyle(category)
        return Label(category.displayName, systemImage: style.symbol)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(style.color.opacity(0.15), in: Capsule())
            .foregroundStyle(style.color)
            .fixedSize()
    }

    private func categoryStyle(_ category: FailureCategory) -> (color: Color, symbol: String) {
        switch category {
        case .compilation: (.red, "hammer")
        case .configuration: (.orange, "gearshape")
        case .taskSelection: (.purple, "questionmark.app")
        case .testFailure: (.pink, "xmark.circle")
        case .dependencyResolution: (.blue, "shippingbox")
        case .executionOther: (.brown, "exclamationmark.circle")
        case .unknown: (.secondary, "questionmark.circle")
        }
    }
}
