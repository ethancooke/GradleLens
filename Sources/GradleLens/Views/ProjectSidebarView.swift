import GradleLensCore
import SwiftUI

struct ProjectSidebarView: View {
    @Bindable var viewModel: AppViewModel

    private func displayName(_ project: GradleProject) -> String {
        let folder = project.rootURL.lastPathComponent
        return viewModel.reviewMode && folder != project.name ? "\(folder) (\(project.name))" : project.name
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Menu {
                Button("Open project…") { Task { await viewModel.chooseProject() } }
                Button("Scan folder…") { Task { await viewModel.chooseFolder() } }
                Button("Manage projects…") { viewModel.showProjectManager = true }
                Button("Explore sample trends…") { viewModel.showTrendSample = true }
                Divider()
                ForEach(viewModel.projects) { project in
                    Button {
                        Task { await viewModel.selectProject(project.id) }
                    } label: {
                        Text("\(viewModel.unreadProjects.contains(project.id) ? "New runs · " : "")\(displayName(project)) · \(PathFormat.abbreviatingHome(project.rootPath))")
                    }
                }
                if let project = viewModel.selectedProject {
                    Divider()
                    Button("Reveal in Finder") { WorkspaceOpener.reveal(project.rootURL) }
                    Button("Forget project…", role: .destructive) { viewModel.pendingRemoval = project.id }
                }
            } label: {
                Label(viewModel.selectedProject.map(displayName) ?? "Open a project", systemImage: "folder")
                    .font(.headline).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .controlSize(.large)
            .help(viewModel.selectedProject?.rootPath ?? "Choose a Gradle project")
            HStack {
                Button("Manage projects…", systemImage: "checklist") { viewModel.showProjectManager = true }
                    .buttonStyle(.link)
                Spacer()
                if viewModel.pendingSuggestions > 0 {
                    Text("\(viewModel.pendingSuggestions) found").foregroundStyle(.secondary)
                } else if !viewModel.unreadProjects.isEmpty {
                    Text("\(viewModel.unreadProjects.count) updated").foregroundStyle(.tint)
                }
            }.font(.callout)
            if viewModel.reviewMode {
                Label("Review · history in memory", systemImage: "memorychip").font(.caption)
            } else if let status = viewModel.captureStatus, status.installed && !status.matchesBundled {
                SettingsLink {
                    Label(status.legacy ? "Review old capture helper" : "Check installed helper", systemImage: "exclamationmark.triangle")
                }.buttonStyle(.link).font(.caption)
            }
            if viewModel.projectMissingFromDisk {
                Label("Archived · project missing", systemImage: "externaldrive.badge.questionmark").font(.caption)
            }
            Picker("View", selection: Binding(
                get: { viewModel.section },
                set: { viewModel.showSection($0) }
            )) {
                Text("Overview").tag(AppViewModel.Section.overview)
                Text("Runs").tag(AppViewModel.Section.runs)
                Text("Trends").tag(AppViewModel.Section.trends)
            }
            .labelsHidden().pickerStyle(.segmented)
        }
        .padding(12)
    }
}
