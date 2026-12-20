import GradleLensCore
import SwiftUI

struct JUnitResultsView: View {
    let report: JUnitReport
    @State private var query = ""
    @State private var filter: JUnitReport.Entry.Outcome?

    var body: some View {
        let matches = report.entries.filter {
            (filter == nil || filter == $0.outcome) && (query.isEmpty || $0.qualifiedName.localizedStandardContains(query))
        }
        Picker("Results", selection: $filter) {
            Text("All \(report.entries.count)").tag(nil as JUnitReport.Entry.Outcome?)
            Text("Passed \(report.passed)").tag(Optional(JUnitReport.Entry.Outcome.passed))
            Text("Failed \(report.failed)").tag(Optional(JUnitReport.Entry.Outcome.failed))
            Text("Passed on retry \(report.recovered)").tag(Optional(JUnitReport.Entry.Outcome.recovered))
            Text("Skipped \(report.skipped)").tag(Optional(JUnitReport.Entry.Outcome.skipped))
        }.pickerStyle(.segmented).labelsHidden()
        TextField("Find a test or class", text: $query).textFieldStyle(.roundedBorder)
        if report.hasRepeatedNames {
            Label("Repeated names are listed separately. Only explicit retry markers confirm a retry.",
                  systemImage: "info.circle")
                .font(.callout).foregroundStyle(.secondary)
        }
        List(matches) { entry in
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.name).font(.body.weight(.medium))
                    if let suite = entry.suite {
                        Text(suite).font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                }.textSelection(.enabled)
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    status(entry.outcome)
                    if entry.retries > 0 {
                        Text(entry.retries == 1 ? "1 retry" : "\(entry.retries) retries")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }.fixedSize()
                Text(entry.duration.map(DurationFormat.display) ?? "—")
                    .monospacedDigit().frame(minWidth: 68, alignment: .trailing)
            }.padding(.vertical, 4)
                .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        }
        .overlay {
            if matches.isEmpty {
                Text(report.entries.isEmpty ? "No test cases in this report." : "No matching test cases.")
                    .foregroundStyle(.secondary)
            }
        }
        Text("Counts follow the test case rows in this file. Times are reported per row and may omit earlier attempts.")
            .font(.caption).foregroundStyle(.secondary)
    }

    private func status(_ outcome: JUnitReport.Entry.Outcome) -> some View {
        Label {
            Text(outcome.rawValue)
        } icon: {
            switch outcome {
            case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
            case .recovered: Image(systemName: "arrow.clockwise.circle").foregroundStyle(.orange)
            case .passed: Image(systemName: "checkmark.circle").foregroundStyle(.green)
            case .skipped: Image(systemName: "minus.circle").foregroundStyle(.secondary)
            }
        }
    }
}
