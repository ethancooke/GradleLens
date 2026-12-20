import GradleLensCore
import SwiftUI

struct TrendSampleView: View {
    @State private var model = AppViewModel(promptsForCapture: false, reviewMode: true)
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("Simulated Gradle runs", systemImage: "chart.xyaxis.line").font(.headline)
                Text("21 days · Generated in memory · Separate from your projects").foregroundStyle(.secondary)
                Spacer()
                if model.section != .overview {
                    Button("Overview") { model.showSection(.overview) }
                }
                if !model.showingTrends {
                    Button("Trends") { model.showTrends() }
                }
                Button("Close sample") { dismiss() }
            }.padding(16)
            Divider()
            if let error = error ?? model.errorMessage {
                Text(error).textSelection(.enabled).padding()
            } else if model.builds.isEmpty {
                ProgressView("Generating sample history…").frame(maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Storefront").font(.title2.bold()).padding([.horizontal, .top])
                        Text("\(model.builds.count.formatted()) runs · 4 commands").foregroundStyle(.secondary).padding()
                        CommandSeriesList(viewModel: model)
                        Divider()
                        Text("Try Build time and Task reuse. Look for the slowdown in week two, then compare P99 after the recovery.")
                            .font(.callout).foregroundStyle(.secondary).padding()
                    }.frame(width: 268)
                    Divider()
                    Group {
                        if model.section == .overview { ProjectOverviewView(viewModel: model) }
                        else if model.showingTrends { TrendView(viewModel: model) }
                        else if model.comparison != nil { BuildCompareView(viewModel: model) }
                        else { BuildDetailView(viewModel: model).id(model.selectedBuildID) }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(width: min(1140, (NSScreen.main?.visibleFrame.width ?? 1280) - 70),
               height: min(780, (NSScreen.main?.visibleFrame.height ?? 880) - 100))
        .task {
            do { try await model.loadTrendSample() }
            catch { self.error = error.localizedDescription }
        }
    }
}
