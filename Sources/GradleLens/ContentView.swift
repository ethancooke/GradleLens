import GradleLensCore
import SwiftUI

struct ContentView: View {
    @State private var viewModel: AppViewModel
    @Environment(\.scenePhase) private var phase
    @State private var started = false
    @State private var issuesVisible = false

    init(viewModel: AppViewModel = AppViewModel()) {
        _viewModel = State(initialValue: viewModel)
    }

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                ProjectSidebarView(viewModel: viewModel)
                Divider()
                if viewModel.showingTrends {
                    CommandSeriesList(viewModel: viewModel)
                } else {
                    BuildListView(viewModel: viewModel)
                }
            }
            .navigationSplitViewColumnWidth(min: 270, ideal: 315, max: 420)
        } detail: {
            VStack(spacing: 0) {
                if let error = viewModel.scopeError {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).padding(8)
                }
                if !viewModel.importIssues.isEmpty {
                    Button {
                        issuesVisible = true
                    } label: {
                        Label("\(viewModel.importIssues.count) import issues · Review details", systemImage: "exclamationmark.triangle")
                    }
                    .buttonStyle(.link).padding(8)
                    .popover(isPresented: $issuesVisible) {
                        ScrollView {
                            Text(viewModel.importIssues.joined(separator: "\n\n")).textSelection(.enabled).padding()
                        }.frame(width: 400, height: 220)
                    }
                }
                if viewModel.section == .overview, viewModel.selectedProject != nil {
                    ProjectOverviewView(viewModel: viewModel)
                } else if viewModel.showingTrends {
                    TrendView(viewModel: viewModel)
                } else if viewModel.comparison != nil {
                    BuildCompareView(viewModel: viewModel)
                } else {
                    BuildDetailView(viewModel: viewModel)
                        .id(viewModel.selectedBuildID)
                }
            }
            .inspector(isPresented: $viewModel.inspectorVisible) {
                ProjectInspectorView(viewModel: viewModel)
                    .inspectorColumnWidth(min: 230, ideal: 260, max: 340)
                    .task { await viewModel.refreshWorkspace() }
            }
        }
        .toolbar {
            Button {
                viewModel.showTrendSample = true
            } label: { Label("Sample trends", systemImage: "chart.xyaxis.line") }
            .help("Explore sample trends with simulated Gradle runs")
            Button {
                viewModel.showCaptureOnboarding = true
            } label: { Label("Capture", systemImage: "terminal") }
            .help("Capture a Gradle run")
            Button {
                Task { await viewModel.refresh() }
            } label: { Label("Refresh", systemImage: "arrow.clockwise") }
            .disabled(viewModel.isIndexing)
            .help("Check for new runs")
            Button {
                viewModel.inspectorVisible.toggle()
            } label: { Label("Workspace now", systemImage: "sidebar.trailing") }
            .help("Current Git, project structure and machine cache")
        }
        .sheet(isPresented: $viewModel.showProjectManager, onDismiss: {
            viewModel.folderForDiscovery = nil
            viewModel.dismissCaptureOnboarding()
            Task { await viewModel.checkForUpdates(force: true) }
        }) {
            ProjectManagerView(viewModel: viewModel)
        }
        .sheet(isPresented: $viewModel.showingHealth) { CaptureHealthView(viewModel: viewModel) }
        .sheet(isPresented: $viewModel.showTrendSample) { TrendSampleView() }
        .sheet(isPresented: $viewModel.showCaptureOnboarding) {
            CaptureOnboardingView(viewModel: viewModel)
        }
        .alert("GradleLens", isPresented: Binding(
            get: { viewModel.errorMessage != nil },
            set: { if !$0 { viewModel.dismissError() } }
        )) { Button("OK") { viewModel.dismissError() } }
        message: { Text(viewModel.errorMessage ?? "") }
        .confirmationDialog("Forget project and its indexed history?", isPresented: Binding(
            get: { viewModel.pendingRemoval != nil }, set: { if !$0 { viewModel.pendingRemoval = nil } }
        ), titleVisibility: .visible, presenting: viewModel.pendingRemoval) { id in
            Button("Forget project", role: .destructive) { Task { await viewModel.removeProject(id) } }
        } message: { id in
            Text("\(id)\nThis deletes the local index for this project. Project files and reports remain. History with missing sources cannot be recovered.")
        }
        .overlay(alignment: .bottom) {
            if let message = viewModel.statusMessage {
                Text(message).font(.callout).padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule()).padding()
                    .task(id: message) {
                        try? await Task.sleep(for: .seconds(3))
                        if !Task.isCancelled && viewModel.statusMessage == message { viewModel.statusMessage = nil }
                    }
            }
        }
        .frame(minWidth: 980, minHeight: 640)
        .onReceive(NotificationCenter.default.publisher(for: .gradleLensOpenProject)) { _ in
            Task { await viewModel.chooseProject() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .gradleLensScanFolder)) { _ in
            Task { await viewModel.chooseFolder() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .gradleLensRefresh)) { _ in
            Task { await viewModel.refresh() }
        }
        .onChange(of: phase) { _, value in
            if started && value == .active && !viewModel.isIndexing {
                Task { await viewModel.refresh() }
            }
        }
        .task {
            guard !started else { return }
            let requested = LaunchArguments.openFolders()
            await viewModel.bootstrap(openingProject: !requested.isEmpty)
            if !requested.isEmpty {
                viewModel.showProjectManager = false
                viewModel.dismissCaptureOnboarding()
                for url in requested.reversed() { await viewModel.openProject(at: url) }
            }
            if CommandLine.arguments.contains("--manage-projects") {
                viewModel.showCaptureOnboarding = false
                viewModel.showProjectManager = true
            }
            if CommandLine.arguments.contains("--sample-trends") {
                viewModel.showProjectManager = false
                viewModel.showCaptureOnboarding = false
                viewModel.showTrendSample = true
            }
            started = true
        }
        .task(id: started) {
            if started { await viewModel.monitorProjects() }
        }
    }
}

extension AppViewModel {
    func chooseProject() async {
        if let url = await FolderPicker.pickFolder(message: "Open a Gradle root and index its local reports") {
            await openProject(at: url)
        }
    }

    func chooseFolder() async {
        if let url = await FolderPicker.pickFolder(message: "Find Gradle roots up to four levels deep. Review projects before watching.", prompt: "Scan") {
            folderForDiscovery = url
            showProjectManager = true
        }
    }
}
