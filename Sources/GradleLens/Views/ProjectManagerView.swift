import GradleLensCore
import SwiftUI

struct ProjectManagerView: View {
    let viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var rules: ProjectRules
    @State private var found = ProjectSuggestions()
    @State private var manual: [GradleProject] = []
    @State private var overrides: [String: Bool] = [:]
    @State private var search = ""
    @State private var scanning = true
    @State private var saving = false
    @State private var installCapture = false
    @State private var error: String?
    @State private var refresh = 0

    init(viewModel: AppViewModel) {
        self.viewModel = viewModel
        var initial = viewModel.projectRules
        if let folder = viewModel.folderForDiscovery?.resolvingSymlinksInPath().path,
           !initial.folders.contains(folder) { initial.folders.append(folder) }
        _rules = State(initialValue: initial)
    }

    private var candidates: [GradleProject] {
        var seen = Set<String>()
        return (viewModel.knownProjects + manual + found.projects)
            .filter { seen.insert($0.id).inserted }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func included(_ row: GradleProject) -> Bool {
        if let choice = overrides[row.id] { return choice }
        if rules.excluded.contains(row.id) { return false }
        return rules.includeNew || viewModel.projects.contains { $0.id == row.id }
    }

    var body: some View {
        let rows = candidates
        let visible = rows.filter {
            search.isEmpty || $0.name.localizedCaseInsensitiveContains(search)
                || $0.rootPath.localizedCaseInsensitiveContains(search)
        }
        let selected = Set(rows.filter(included).map(\.id))
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Manage projects").font(.title2.bold())
                Spacer()
                Button("Add project…", systemImage: "plus") { Task { await addProject() } }
            }
            Text("Checked projects appear in the sidebar. GradleLens picks up their reports while open. Uncheck a project to pause it and keep its history.")
                .foregroundStyle(.secondary)
            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Toggle("Find Android Studio and IntelliJ recents", isOn: $rules.ideRecents)
                        Spacer()
                        Button("Watch folder…", systemImage: "folder.badge.plus") {
                            Task { await addFolder() }
                        }
                    }
                    if !rules.folders.isEmpty {
                        ScrollView {
                            VStack(spacing: 6) {
                                ForEach(rules.folders, id: \.self) { path in
                                    HStack {
                                        Label(PathFormat.abbreviatingHome(path), systemImage: "folder")
                                            .lineLimit(1).truncationMode(.middle).help(path)
                                        Spacer()
                                        if found.unavailable.contains(path) {
                                            Text("Unavailable").foregroundStyle(.orange)
                                        }
                                        Button("Stop watching") { rules.folders.removeAll { $0 == path } }
                                            .buttonStyle(.link)
                                    }
                                }
                            }
                        }.frame(height: min(78, CGFloat(rules.folders.count * 26)))
                    }
                    Toggle("Automatically include new projects", isOn: $rules.includeNew)
                    Text("Checks these sources about once a minute. Exclusions take priority. Removing a source keeps projects already included.")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(6)
            }
            HStack {
                TextField("Filter names or paths", text: $search).textFieldStyle(.roundedBorder)
                if scanning { ProgressView().controlSize(.small) }
                Button { refresh += 1 } label: { Label("Find again", systemImage: "arrow.clockwise") }
                    .labelStyle(.iconOnly).help("Check discovery sources now")
                Button("Check shown") { for row in visible { overrides[row.id] = true } }
                Button("Uncheck shown") { for row in visible { overrides[row.id] = false } }
            }
            List(visible) { row in
                Toggle(isOn: Binding(get: { included(row) }, set: { overrides[row.id] = $0 })) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.name).font(.headline)
                            Text(PathFormat.abbreviatingHome(row.rootPath))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        Text(source(row)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.checkbox).help(row.rootPath).padding(.vertical, 3)
            }
            .listStyle(.inset).border(.separator)
            .overlay {
                if visible.isEmpty && !scanning {
                    Text(rows.isEmpty ? "Choose a discovery source or add a project." : "No matching projects.")
                        .foregroundStyle(.secondary)
                }
            }
            if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            if let status = viewModel.captureStatus, !viewModel.reviewMode {
                if !status.installed {
                    Toggle("Capture ordinary Gradle and IDE builds for checked projects", isOn: $installCapture)
                    if installCapture {
                        Text("Installs \(PathFormat.abbreviatingHome(status.path)). It loads for every build in this Gradle home. Incompatible versions may fail. Turn it off in Settings.")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("With capture off, GradleLens automatically imports existing profiles and launcher reports.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else if status.matchesBundled {
                    Label("Automatic capture for checked projects · Manage helper in Settings", systemImage: "checkmark.circle")
                        .font(.callout)
                } else {
                    Text("An older or different helper may capture other projects. Review it in Settings.").foregroundStyle(.orange)
                }
            }
            Divider()
            HStack {
                Text("\(selected.count) of \(rows.count) included").foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(installCapture ? "Apply and install helper" : "Apply") {
                    saving = true
                    Task {
                        defer { saving = false }
                        do {
                            try await viewModel.applyProjects(rules, candidates: rows, included: selected)
                            if installCapture { viewModel.manageHelper(.install) }
                            dismiss()
                        } catch { self.error = error.localizedDescription }
                    }
                }.keyboardShortcut(.defaultAction).disabled(scanning || (installCapture && selected.isEmpty && !rules.includeNew))
            }
        }
        .disabled(saving).interactiveDismissDisabled(saving)
        .padding(22).frame(width: 680, height: 620)
        .onAppear { viewModel.refreshCaptureStatus() }
        .task(id: ScanKey(rules: rules, refresh: refresh)) {
            scanning = true
            let result = await viewModel.previewProjects(rules)
            guard !Task.isCancelled else { return }
            found = result
            scanning = false
        }
    }

    private struct ScanKey: Equatable {
        let rules: ProjectRules
        let refresh: Int
    }

    private func source(_ row: GradleProject) -> String {
        switch row.source {
        case .folderScan: "Folder"
        case .ideRecents: "IDE"
        case .manual: "Manual"
        }
    }

    private func addProject() async {
        guard let url = await FolderPicker.pickFolder(message: "Choose a Gradle root to include") else { return }
        do {
            let project = try await ProjectDiscoveryService().project(at: url, source: .manual)
            manual.append(project)
            overrides[project.id] = true
            search = ""
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func addFolder() async {
        guard let url = await FolderPicker.pickFolder(
            message: "Find Gradle roots up to four levels deep. Apply to keep watching.", prompt: "Find projects"
        ) else { return }
        let path = url.resolvingSymlinksInPath().path
        if !rules.folders.contains(path) { rules.folders.append(path) }
    }
}
