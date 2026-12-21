import GradleLensCore
import Observation
import SwiftUI

@Observable
final class CacheOperationsFilterModel {
    var location: CacheLocation?
    var outcome: CacheOperationOutcome?
    var searchText: String = ""

    func matches(_ operation: CacheOperation) -> Bool {
        if let location, operation.location != location {
            return false
        }
        if let outcome, operation.outcome != outcome {
            return false
        }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            let taskMatch = operation.taskPath.localizedCaseInsensitiveContains(query)
            let keyMatch = operation.cacheKey?.localizedCaseInsensitiveContains(query) ?? false
            if !taskMatch && !keyMatch {
                return false
            }
        }
        return true
    }
}

struct CacheOperationsView: View {
    let report: CacheOperationsReport
    let originLinks: [Int: CacheOriginLink]
    let keyChanges: [CacheKeyChange]

    @State private var filter = CacheOperationsFilterModel()

    init(
        report: CacheOperationsReport,
        originLinks: [Int: CacheOriginLink] = [:],
        keyChanges: [CacheKeyChange] = []
    ) {
        self.report = report
        self.originLinks = originLinks
        self.keyChanges = keyChanges
    }

    private var summary: CacheOperationsSummary {
        CacheOperationsSummary(report: report)
    }

    private var filteredOperations: [(index: Int, operation: CacheOperation)] {
        report.operations.enumerated()
            .filter { filter.matches($0.element) }
            .map { (index: $0.offset, operation: $0.element) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            summaryPanel
            if !keyChanges.isEmpty {
                keyChangesPanel
            }
            operationsPanel
        }
    }

    private var summaryPanel: some View {
        RunPanel {
            HStack(alignment: .firstTextBaseline) {
                Text("Cache operations")
                    .font(.headline)
                Spacer()
                Text(report.coverage.rawValue)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(coverageColor.opacity(0.16), in: Capsule())
                    .foregroundStyle(coverageColor)
                    .accessibilityLabel("Coverage: \(report.coverage.rawValue)")
            }

            if report.coverage == .missing || report.coverage == .disabled {
                Text("Build-cache operations were not observed for this run.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else if report.coverage == .partial {
                Text("Cache operation coverage is partial. Counts reflect observed operations only.")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 115), spacing: 12)], alignment: .leading, spacing: 10) {
                RunMetric("Local hits", summary.localHits.formatted())
                RunMetric("Local misses", summary.localMisses.formatted())
                RunMetric("Local stores", summary.localStores.formatted())
                RunMetric("Remote hits", summary.remoteHits.formatted())
                RunMetric("Remote misses", summary.remoteMisses.formatted())
                RunMetric("Remote stores", summary.remoteStores.formatted())
                RunMetric("Failures", summary.totalFailures.formatted())
                RunMetric("Hit rate", summary.observedHitRate.map { ($0 * 100).formatted(.number.precision(.fractionLength(0...1))) + "%" } ?? "—")
            }

            HStack(spacing: 16) {
                if let loadDuration = summary.totalLoadDuration {
                    LabeledContent("Load time", value: DurationFormat.display(loadDuration))
                }
                if let storeDuration = summary.totalStoreDuration {
                    LabeledContent("Store time", value: DurationFormat.display(storeDuration))
                }
                if let loadedBytes = summary.totalArchiveBytesLoaded {
                    LabeledContent("Loaded", value: ByteFormat.display(loadedBytes))
                }
                if let storedBytes = summary.totalArchiveBytesStored {
                    LabeledContent("Stored", value: ByteFormat.display(storedBytes))
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private var keyChangesPanel: some View {
        RunPanel {
            Text("Cache key changes")
                .font(.headline)
            ForEach(Array(keyChanges.enumerated()), id: \.offset) { _, change in
                keyChangeRow(change)
            }
        }
    }

    @ViewBuilder
    private func keyChangeRow(_ change: CacheKeyChange) -> some View {
        HStack(spacing: 10) {
            Text(change.taskPath)
                .font(.system(.callout, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            switch change {
            case .changed(_, let previousKey, let currentKey):
                Text("\(String(previousKey.prefix(8))) -> \(String(currentKey.prefix(8)))")
                    .font(.caption.monospaced())
                    .foregroundStyle(.orange)
                    .accessibilityLabel("Cache key changed from \(previousKey) to \(currentKey)")
            case .unchanged(_, let key):
                Text("Unchanged (\(String(key.prefix(8))))")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Cache key unchanged: \(key)")
            case .unobserved:
                Text("Key unobserved")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Cache key unobserved")
            }
        }
    }

    private var operationsPanel: some View {
        RunPanel {
            HStack(spacing: 10) {
                Text("Operations (\(filteredOperations.count))")
                    .font(.headline)
                Spacer()
                Picker("Location", selection: $filter.location) {
                    Text("All locations").tag(CacheLocation?.none)
                    ForEach(CacheLocation.allCases, id: \.self) { loc in
                        Text(loc.displayName).tag(Optional(loc))
                    }
                }
                .labelsHidden()
                .frame(width: 120)
                .accessibilityLabel("Filter by cache location")

                Picker("Outcome", selection: $filter.outcome) {
                    Text("All outcomes").tag(CacheOperationOutcome?.none)
                    ForEach(CacheOperationOutcome.allCases, id: \.self) { outcome in
                        Text(outcome.displayName).tag(Optional(outcome))
                    }
                }
                .labelsHidden()
                .frame(width: 125)
                .accessibilityLabel("Filter by cache outcome")

                TextField("Filter task or key", text: $filter.searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 170)
                    .accessibilityLabel("Filter operations by task path or cache key")
            }

            if filteredOperations.isEmpty {
                Text(report.operations.isEmpty ? "No cache operations recorded." : "No operations match the active filters.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                Divider()
                ForEach(filteredOperations, id: \.index) { item in
                    operationRow(item.operation, origin: originLinks[item.index])
                    if item.index != filteredOperations.last?.index {
                        Divider()
                    }
                }
            }
        }
    }

    private func operationRow(_ op: CacheOperation, origin: CacheOriginLink?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(op.taskPath)
                    .font(.system(.callout, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Spacer()
                locationTag(op.location)
                kindTag(op.kind)
                outcomeBadge(op.outcome)
            }

            HStack(spacing: 12) {
                if let key = op.truncatedCacheKey {
                    Text("Key \(key)")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .help(op.cacheKey ?? key)
                        .accessibilityLabel("Cache key prefix \(key)")
                } else {
                    Text("Key unobserved")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }

                if let duration = op.duration {
                    Text(DurationFormat.display(duration))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                if let bytes = op.archiveSizeBytes {
                    Text(ByteFormat.display(bytes))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                if let category = op.errorCategory {
                    Text("Error: \(category)")
                        .font(.caption.monospaced())
                        .foregroundStyle(.red)
                }

                Spacer()

                if op.kind == .load && op.outcome == .hit, let origin {
                    originBadge(origin)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func locationTag(_ location: CacheLocation) -> some View {
        Text(location.displayName)
            .font(.caption)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.secondary.opacity(0.14), in: Capsule())
            .foregroundStyle(.secondary)
    }

    private func kindTag(_ kind: CacheOperationKind) -> some View {
        Text(kind.displayName)
            .font(.caption)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.secondary.opacity(0.10), in: Capsule())
            .foregroundStyle(.primary)
    }

    private func outcomeBadge(_ outcome: CacheOperationOutcome) -> some View {
        let color: Color = switch outcome {
        case .hit: .teal
        case .miss: .orange
        case .stored: .green
        case .notStored: .secondary
        case .failed: .red
        case .unknown: .secondary
        }
        return Text(outcome.displayName)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.16), in: Capsule())
            .foregroundStyle(color)
    }

    @ViewBuilder
    private func originBadge(_ origin: CacheOriginLink) -> some View {
        switch origin {
        case .verified(let producerRunID, _, let cacheKey, let location):
            Label("Verified origin", systemImage: "checkmark.seal.fill")
                .font(.caption.weight(.medium))
                .foregroundStyle(.green)
                .help("Matched \(location.displayName.lowercased()) store of key \(cacheKey) in run \(producerRunID.uuidString).")
                .accessibilityLabel("Verified origin in run \(producerRunID.uuidString)")
        case .unverified(let reason):
            Label("Unverified origin", systemImage: "questionmark.circle")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .help(reason.rawValue)
                .accessibilityLabel("Unverified origin: \(reason.rawValue)")
        }
    }

    private var coverageColor: Color {
        switch report.coverage {
        case .observed: .green
        case .empty: .teal
        case .partial: .orange
        case .missing, .disabled: .secondary
        }
    }
}
