import GradleLensCore
import SwiftUI

struct TimelineView: View {
    let tasks: [ProfileTask]
    let inspect: (ProfileTask) -> Void
    @State private var expanded = false

    var body: some View {
        let metrics = TaskTiming(tasks)
        let timed = !metrics.ordered.isEmpty
        let rows = timed ? metrics.ordered : tasks.sorted { $0.duration > $1.duration }
        let scale = max(0.001, timed ? metrics.span : rows.first?.duration ?? 0)
        VStack(alignment: .leading, spacing: 10) {
            Text(timed ? "Task timeline" : "Longest tasks").font(.headline)
            if timed {
                Text("\(DurationFormat.display(metrics.span)) span   ·   \(DurationFormat.display(metrics.busy)) busy   ·   \(DurationFormat.display(metrics.work)) summed work")
                    .font(.callout.monospacedDigit())
                Text("From the first task. Overlapping bars ran concurrently. \(rows.count) of \(tasks.count) tasks timed.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(rows.prefix(expanded ? rows.count : 8)) { task in
                Button { inspect(task) } label: {
                    HStack {
                        Text(task.path).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        GeometryReader { proxy in
                            let x = timed ? max(0, (task.startOffset ?? 0) - metrics.first) / scale : 0
                            Capsule().fill(.quaternary)
                            Capsule().fill(task.result.barColor)
                                .frame(width: task.duration == 0 ? 0 : max(1, proxy.size.width * task.duration / scale))
                                .offset(x: proxy.size.width * x)
                        }.frame(height: 9).clipped()
                        Text(DurationFormat.display(task.duration)).monospacedDigit().frame(width: 72, alignment: .trailing)
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("\(task.path) · \(task.result.displayName)")
                .accessibilityLabel("\(task.path), \(task.result.displayName), \(DurationFormat.display(task.duration))")
            }
            if rows.count > 8 {
                Button(expanded ? "Show fewer" : "Show all \(rows.count) tasks") { expanded.toggle() }.buttonStyle(.link)
            }
        }
    }
}
