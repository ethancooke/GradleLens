import GradleLensCore
import Observation
import SwiftUI

@Observable
final class RepositoryDelaysExpansionModel {
    var expandedRepositoryIDs: Set<String> = []

    func binding(for repositoryID: String) -> Binding<Bool> {
        Binding(
            get: { self.expandedRepositoryIDs.contains(repositoryID) },
            set: { isExpanded in
                if isExpanded {
                    self.expandedRepositoryIDs.insert(repositoryID)
                } else {
                    self.expandedRepositoryIDs.remove(repositoryID)
                }
            }
        )
    }
}

struct RepositoryDelaysView: View {
    let report: RepositoryDelayReport

    @State private var expansion = RepositoryDelaysExpansionModel()

    var body: some View {
        RunPanel {
            header
            coverageNotice

            if report.coverage != .missing && report.coverage != .disabled {
                metricsGrid
            }

            if report.summaries.isEmpty {
                emptyBody
            } else {
                Divider()
                ForEach(report.summaries) { summary in
                    repositorySection(summary)
                    if summary.id != report.summaries.last?.id {
                        Divider()
                    }
                }
            }

            Divider()
            privacyFooter
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Repository delays")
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
    }

    @ViewBuilder
    private var coverageNotice: some View {
        switch report.coverage {
        case .missing:
            Text("Missing — public Gradle APIs do not emit per-request network timings, transfer sizes, or HTTP failure codes.")
                .font(.callout)
                .foregroundStyle(.secondary)
        case .disabled:
            Text("Disabled — repository delay observation was turned off for this run.")
                .font(.callout)
                .foregroundStyle(.secondary)
        case .partial:
            Text("Partial coverage — totals reflect observed repository requests only.")
                .font(.callout)
                .foregroundStyle(.orange)
        case .empty:
            Text("Observed empty — zero repository requests were recorded for this run.")
                .font(.callout)
                .foregroundStyle(.secondary)
        case .observed:
            EmptyView()
        }
    }

    private var metricsGrid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 12)], alignment: .leading, spacing: 10) {
            RunMetric("Requests", report.totalRequests.formatted())
            RunMetric("Failures", report.totalFailures.formatted())
            RunMetric("Network duration", DurationFormat.display(report.totalDuration))
            RunMetric("Transfer size", ByteFormat.display(report.totalTransferBytes))
        }
    }

    @ViewBuilder
    private var emptyBody: some View {
        if report.coverage == .observed {
            Text("No repository requests recorded.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.vertical, 4)
        }
    }

    private func repositorySection(_ summary: RepositorySummary) -> some View {
        let events = report.events.filter { $0.repositoryLabel == summary.repositoryLabel }
        return DisclosureGroup(isExpanded: expansion.binding(for: summary.id)) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(events) { event in
                    requestRow(event)
                }
            }
            .padding(.top, 6)
        } label: {
            repositoryRowHeader(summary)
        }
    }

    private func repositoryRowHeader(_ summary: RepositorySummary) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(summary.repositoryLabel)
                    .font(.system(.callout, design: .monospaced).weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)

                if summary.isPrivateRepository {
                    Text("Private")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.16), in: Capsule())
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Private repository address redacted")
                }

                Spacer()

                Text(DurationFormat.display(summary.totalDuration))
                    .font(.callout.monospacedDigit().weight(.medium))
            }

            HStack(spacing: 12) {
                Text("\(summary.requestCount) \(summary.requestCount == 1 ? "request" : "requests")")
                if summary.failureCount > 0 {
                    Text("\(summary.failureCount) \(summary.failureCount == 1 ? "failure" : "failures")")
                        .foregroundStyle(.red)
                } else {
                    Text("0 failures")
                }
                if let p50 = summary.p50Duration {
                    Text("P50 \(DurationFormat.display(p50))")
                }
                Text(ByteFormat.display(summary.totalTransferBytes))

                if !summary.failuresByOutcome.isEmpty {
                    let breakdown = summary.failuresByOutcome
                        .sorted { $0.key.rawValue < $1.key.rawValue }
                        .map { "\($0.value) \($0.key.displayName.lowercased())" }
                        .joined(separator: ", ")
                    Text(breakdown)
                        .foregroundStyle(.orange)
                }
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func requestRow(_ event: RepositoryRequestEvent) -> some View {
        HStack(spacing: 10) {
            Text(event.kind.displayName)
                .font(.caption.weight(.medium))
                .frame(width: 64, alignment: .leading)

            outcomeBadge(event.outcome)

            if let status = event.httpStatus {
                Text("HTTP \(status)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if let config = event.configurationPath {
                Text(config)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()

            if let bytes = event.transferBytes {
                Text(ByteFormat.display(bytes))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Text(DurationFormat.display(event.duration))
                .font(.caption.monospacedDigit())
                .frame(width: 64, alignment: .trailing)
        }
        .padding(.vertical, 2)
        .padding(.leading, 8)
        .accessibilityElement(children: .combine)
    }

    private func outcomeBadge(_ outcome: RepositoryRequestOutcome) -> some View {
        let color: Color = switch outcome {
        case .succeeded: .green
        case .notFound, .offlineUnavailable: .orange
        case .timeout, .unauthorized, .connectionFailed, .serverError: .red
        case .unknown: .secondary
        }
        return Text(outcome.displayName)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.16), in: Capsule())
            .foregroundStyle(color)
    }

    private var privacyFooter: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(
                "Credentials, query strings and private repository addresses are excluded by default.",
                systemImage: "lock.shield"
            )
            .font(.caption)
            .foregroundStyle(.secondary)

            let totalRedacted = report.redactedPrivateAddressCount
                + report.redactedCredentialCount
                + report.redactedQueryCount
            if totalRedacted > 0 {
                Text(redactionSummary)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var redactionSummary: String {
        var parts: [String] = []
        if report.redactedPrivateAddressCount > 0 {
            parts.append("\(report.redactedPrivateAddressCount) private address")
        }
        if report.redactedCredentialCount > 0 {
            parts.append("\(report.redactedCredentialCount) credential")
        }
        if report.redactedQueryCount > 0 {
            parts.append("\(report.redactedQueryCount) query string")
        }
        return "Redacted: " + parts.joined(separator: ", ") + "."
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
