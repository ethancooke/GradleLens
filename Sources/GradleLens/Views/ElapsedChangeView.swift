import GradleLensCore
import SwiftUI

struct ElapsedChangeView: View {
    let change: ElapsedChange
    let related: [ElapsedChange]
    let viewModel: AppViewModel
    @State private var expanded = false
    @State private var inspected: ProfileTask?
    @State private var inspectingReference = false

    var body: some View {
        let parts = change.parts
        let visible = Array(parts.prefix(expanded ? parts.count : 3))
        let balance = parts.dropFirst(visible.count).reduce(0) { $0 + $1.delta }
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(change.delta > 0 ? "Where the extra time went" : "Where the time changed").font(.headline)
                Spacer()
                Text("\(change.baseline.durationLabel) → \(change.candidate.durationLabel)")
                    .font(.callout.monospacedDigit())
            }
            ForEach(visible, id: \.self) { part in
                HStack(alignment: .top, spacing: 12) {
                    Text(DurationFormat.signed(part.delta)).monospacedDigit().fontWeight(.semibold)
                        .foregroundStyle(part.delta > 0 ? Color.orange : Color.secondary)
                        .frame(minWidth: 66, alignment: .trailing)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline) {
                            if part.kind == .task, let path = part.paths.first {
                                Button(path) { inspect(path, reference: part.removed) }.font(.body.monospaced()).buttonStyle(.link)
                            } else {
                                Text(part.title).fontWeight(.medium)
                            }
                            if repeats(part) {
                                Text("All \(related.count) runs").font(.caption.weight(.medium))
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(.quaternary, in: Capsule()).fixedSize()
                            }
                        }
                        Text(part.description).font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                }
            }
            if parts.count > 3 {
                Button(expanded ? "Hide smaller changes" : "\(DurationFormat.signed(balance))  ·  Show \(parts.count - 3) smaller changes") {
                    expanded.toggle()
                }.buttonStyle(.link)
            }
            Divider()
            HStack {
                Text(related.isEmpty ? "Net change from A to B" : "Net change from the run nearest the median")
                Spacer()
                Text(DurationFormat.signed(change.delta)).monospacedDigit().bold()
            }
            .font(.callout)
            if let tip = suggestion {
                Label(tip, systemImage: "magnifyingglass").font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Task times are summed, then adjusted for overlap. The numbers describe observed timings. Potential savings are unknown.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .sheet(item: $inspected) { task in
            TaskInspector(viewModel: viewModel, task: task, record: inspectingReference ? change.baseline : change.candidate)
        }
    }

    private func inspect(_ path: String, reference: Bool) {
        Task {
            do {
                inspectingReference = reference
                inspected = try await viewModel.taskForFinding(path, run: reference ? change.baseline : change.candidate)
            } catch { viewModel.errorMessage = error.localizedDescription }
        }
    }

    private func repeats(_ part: ElapsedChange.Part) -> Bool {
        guard related.count > 1, abs(part.delta) >= 0.25, part.kind != .other else { return false }
        return related.allSatisfy { run in
            run.parts.contains {
                $0.kind == part.kind && Set($0.paths) == Set(part.paths) &&
                    Set($0.changedInputs) == Set(part.changedInputs) && $0.removed == part.removed &&
                    $0.delta.sign == part.delta.sign && abs($0.delta) >= 0.25
            }
        }
    }

    private var suggestion: String? {
        guard change.delta > 0, let top = change.parts.first(where: { $0.delta >= 0.25 }) else { return nil }
        let sequence = change.parts.first { $0.kind == .overlap && $0.delta >= 0.25 && $0.paths.count == 2 }
        if let sequence {
            return "Check dependencies and ordering rules around \(sequence.paths[1]). The timeline shows the order, but cannot identify the rule."
        }
        switch top.kind {
        case .task: return "Start with \(top.title). Compare its inputs and implementation with the reference build."
        case .reran: return "Review the execution reasons for \(top.paths.first ?? "these tasks") and check which inputs or outputs changed."
        case .before: return "Check startup and configuration in a Gradle profile. Task events alone cannot separate them."
        case .after: return "Check finalization and shutdown in the original build output."
        case .overlap, .gaps: return "Check the timeline for fewer runnable tasks, ordering constraints or a worker limit."
        case .other: return nil
        }
    }
}
