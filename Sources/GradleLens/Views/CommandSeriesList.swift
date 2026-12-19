import GradleLensCore
import SwiftUI

struct CommandSeriesList: View {
    @Bindable var viewModel: AppViewModel

    var body: some View {
        let commands = viewModel.commandSeries
        List(selection: commandSelection) {
            ForEach(commands) { series in
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(series.key).font(.body.weight(.medium)).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        if series.recentDurations.count >= 2 {
                            DurationSparkline(durations: series.recentDurations)
                        }
                    }
                    HStack(spacing: 7) {
                        Text("\(series.runCount.formatted()) run\(series.runCount == 1 ? "" : "s")")
                        if let median = series.medianDuration {
                            Text("P50 \(DurationFormat.display(median))")
                        }
                        if series.failureRate > 0 {
                            Text(series.failureRate.formatted(.percent.precision(.fractionLength(0...1))) + " failed")
                                .foregroundStyle(.red)
                        }
                    }
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.8)
                }
                .help("\(series.key) · All history")
                .tag(series.key)
                .padding(.vertical, 3)
            }
        }
        .navigationTitle(viewModel.selectedProject?.name ?? "Trends")
        .navigationSubtitle("\(commands.count) command\(commands.count == 1 ? "" : "s")")
    }

    private var commandSelection: Binding<String?> {
        Binding(
            get: { viewModel.selectedCommandOrDefault },
            set: { key in
                if let key { viewModel.showTrends(for: key) }
            }
        )
    }
}
