import Foundation
import GradleLensCore

@MainActor
@Observable
final class AppViewModel {
    private static let lastProjectKey = "GradleLens.lastProjectPath"
    private static let capturePromptedKey = "GradleLens.capturePrompted"

    private let monitor = ReportMonitor()
    private var monitorBusy = false
    private(set) var projectRules = ProjectRules()
    private(set) var knownProjects: [GradleProject] = []
    private(set) var suggestions = ProjectSuggestions()
    private(set) var unreadProjects = Set<String>()
    var showProjectManager = false
    var folderForDiscovery: URL?
    var scopeError: String?
    var projects: [GradleProject] = []
    var selectedProjectID: String?
    var builds: [BuildRecord] = []
    var selectedBuildID: UUID?
    var selectedDetail: BuildDetail?
    var recentChange: BuildComparison?
    var cacheOverview: BuildCacheOverview?
    var gitContext: GitContext?
    var projectStructure: ProjectStructure?
    var searchText = ""
    var outcomeFilter: BuildOutcome?
    var taskSearch = ""
    var taskResultFilter: TaskResult?
    var isLoading = false
    var isIndexing = false
    var statusMessage: String?
    var errorMessage: String?
    var inspectorVisible = false
    var pendingRemoval: String?
    var importIssues: [String] = []
    var returningToTrend = false
    private var selectionGeneration = UUID()
    private var detailGeneration = UUID()
    private var comparisonGeneration = UUID()
    private var refreshGeneration = UUID()
    var projectMissingFromDisk = false
    var compareBaselineID: UUID?
    var compareCandidateID: UUID?
    var comparison: BuildComparison?
    var captureStatus: CaptureInstallStatus?
    var showCaptureOnboarding = false
    enum Section { case overview, runs, trends }
    private(set) var section = Section.overview
    var showingTrends: Bool { section == .trends }
    var overviewRange = TrendRange()
    var overviewCommand: String?
    var showingHealth = false
    private var scopeIncluded = false
    var isSample: Bool { reviewMode && selectedProjectID == TrendSample.projectID }
    var health: CaptureHealth {
        CaptureHealth(history: builds, status: captureStatus, included: scopeIncluded && scopeError == nil,
                      wrapper: projectStructure?.gradleVersion, missing: projectMissingFromDisk, review: reviewMode,
                      issues: importIssues + [scopeError].compactMap { $0 })
    }
    var selectedCommandKey: String?
    var trendRange = TrendRange()
    var trendBranch: String?
    var trendResolution: TrendResolution = .day
    var trendMetric: TrendMetric = .elapsed
    var trendTask: String?
    var trendSource: TimingBasis?
    var trendSelection: Date?
    var showTrendSample = false

    private var store: BuildHistoryStore?
    private let discovery: ProjectDiscoveryService
    private let indexer: BuildIndexer
    private let cacheInspector: BuildCacheInspector
    private let git: GitService
    private let captureInstaller: CaptureScriptInstaller
    private let syncsProjectList: Bool
    private let autoImportIDERecents: Bool
    private let promptsForCapture: Bool
    let reviewMode: Bool
    private let defaults: UserDefaults

    init(
        store: BuildHistoryStore? = nil,
        discovery: ProjectDiscoveryService = ProjectDiscoveryService(),
        indexer: BuildIndexer = BuildIndexer(),
        cacheInspector: BuildCacheInspector = BuildCacheInspector(),
        git: GitService = GitService(),
        captureInstaller: CaptureScriptInstaller? = nil,
        autoImportIDERecents: Bool = false,
        promptsForCapture: Bool = true,
        reviewMode: Bool = false,
        defaults: UserDefaults = .standard
    ) {
        self.store = store
        self.discovery = discovery
        self.indexer = indexer
        self.cacheInspector = cacheInspector
        self.git = git
        self.captureInstaller = captureInstaller ?? CaptureScriptInstaller()
        self.syncsProjectList = !reviewMode && (store == nil || captureInstaller != nil)
        self.autoImportIDERecents = autoImportIDERecents
        self.promptsForCapture = promptsForCapture
        self.reviewMode = reviewMode
        self.defaults = defaults
    }

    var selectedProject: GradleProject? {
        projects.first { $0.id == selectedProjectID }
    }

    var selectedBuild: BuildRecord? {
        builds.first { $0.id == selectedBuildID }
    }

    var filteredBuilds: [BuildRecord] {
        builds.filter { record in
            if let outcomeFilter, record.outcome != outcomeFilter { return false }
            let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { return true }
            return record.requestedTasksLabel.localizedCaseInsensitiveContains(query)
                || record.outcome.displayName.localizedCaseInsensitiveContains(query)
                || (record.gradleVersion?.localizedCaseInsensitiveContains(query) ?? false)
                || (record.gitBranch?.localizedCaseInsensitiveContains(query) ?? false)
                || record.context.failedTasks.contains { $0.localizedCaseInsensitiveContains(query) }
                || record.context.basis.rawValue.localizedCaseInsensitiveContains(query)
        }
    }

    func bootstrap(openingProject: Bool = false) async {
        isLoading = true
        defer { isLoading = false }
        do {
            if store == nil {
                store = try reviewMode ? BuildHistoryStore.inMemory() : BuildHistoryStore.applicationDefault()
            }
            projectRules = try await requireStore().projectRules()
            var loaded = try await requireStore().allProjects()
            if loaded.isEmpty && autoImportIDERecents {
                let recents = await discovery.importIDERecents()
                for project in recents {
                    try await requireStore().upsertProject(project)
                }
                loaded = try await requireStore().allProjects()
                if !recents.isEmpty {
                    statusMessage = "Imported \(recents.count) Gradle project\(recents.count == 1 ? "" : "s") from Android Studio / IntelliJ recents."
                }
            }
            knownProjects = loaded
            projects = loaded.filter { !projectRules.excluded.contains($0.id) }
            syncHelper()
            refreshCaptureStatus()

            if !reviewMode, let last = defaults.string(forKey: Self.lastProjectKey),
               projects.contains(where: { $0.id == last })
            {
                await selectProject(last)
            } else if let first = projects.first {
                await selectProject(first.id)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        guard !openingProject else { return }
        if projects.isEmpty && !reviewMode && promptsForCapture && !defaults.bool(forKey: Self.capturePromptedKey) {
            showProjectManager = true
        } else {
            considerCaptureOnboarding()
        }
    }

    func openProject(at url: URL) async {
        do {
            let project = try await discovery.project(at: url, source: .manual)
            var rules = projectRules
            rules.excluded.remove(project.id)
            try await requireStore().updateProjects([project], rules: rules)
            projectRules = rules
            try await reloadProjects()
            await selectProject(project.id)
            statusMessage = "Opened \(project.name)"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func scanFolder(at url: URL) async {
        isLoading = true
        defer { isLoading = false }
        do {
            let found = await discovery.scan(folder: url)
            for project in found {
                if let existing = try await requireStore().project(id: project.id) {
                    try await requireStore().upsertProject(
                        GradleProject(
                            rootPath: existing.rootPath,
                            name: project.name,
                            lastOpenedAt: existing.lastOpenedAt,
                            lastIndexedAt: existing.lastIndexedAt,
                            source: existing.source
                        )
                    )
                } else {
                    try await requireStore().upsertProject(project)
                }
            }
            try await reloadProjects()
            if let first = projects.first, selectedProjectID == nil {
                await selectProject(first.id)
            }
            statusMessage = found.isEmpty
                ? "No Gradle projects found in that folder."
                : "Found \(found.count) Gradle project\(found.count == 1 ? "" : "s")."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func selectProject(_ id: String?) async {
        if let id {
            guard !projectRules.excluded.contains(id) else { return }
            unreadProjects.remove(id)
        }
        let generation = UUID()
        selectionGeneration = generation
        detailGeneration = UUID()
        selectedProjectID = id
        selectedBuildID = nil
        selectedDetail = nil
        recentChange = nil
        builds = []
        gitContext = nil
        projectStructure = nil
        projectMissingFromDisk = false
        taskSearch = ""
        taskResultFilter = nil
        searchText = ""
        outcomeFilter = nil
        importIssues = []
        selectCommand(nil)
        section = .overview
        overviewCommand = nil
        showingHealth = false
        scopeIncluded = false
        returningToTrend = false
        clearComparison()
        guard let id else { return }
        if !reviewMode { defaults.set(id, forKey: Self.lastProjectKey) }
        do {
            guard let project = try await requireStore().project(id: id), generation == selectionGeneration else { return }
            try await requireStore().upsertProject(project.touchingOpened())
            try await reloadProjects()
            guard generation == selectionGeneration else { return }
            await refresh()
        } catch {
            if generation == selectionGeneration { errorMessage = error.localizedDescription }
        }
    }

    func selectBuild(_ id: UUID?) async {
        let token = UUID()
        detailGeneration = token
        let changingBuild = id != selectedBuildID
        selectedBuildID = id
        if changingBuild {
            selectedDetail = nil
            recentChange = nil
            taskSearch = ""
            taskResultFilter = nil
        }
        guard let id, let record = builds.first(where: { $0.id == id }) else {
            selectedDetail = nil
            recentChange = nil
            return
        }
        if selectedCommandKey != record.commandKey { selectCommand(record.commandKey) }
        selectedCommandKey = record.commandKey
        do {
            let detail = try await requireStore().detail(for: record)
            guard token == detailGeneration else { return }
            selectedDetail = detail
            if let previous = record.previous(in: builds) {
                let baseline = try await requireStore().detail(for: previous)
                let change = await indexer.compare(baseline, detail)
                if token == detailGeneration { recentChange = change }
            } else {
                recentChange = nil
            }
        } catch {
            if token == detailGeneration { errorMessage = error.localizedDescription }
        }
    }

    func refresh(automatic: Bool = false) async {
        if !automatic { refreshCaptureStatus() }
        guard let project = selectedProject else { return }
        let token = UUID()
        refreshGeneration = token
        let selection = selectionGeneration
        let compareToken = comparisonGeneration
        isIndexing = true
        defer { if token == refreshGeneration { isIndexing = false } }
        do {
            let store = try requireStore()
            projectMissingFromDisk = !FileManager.default.fileExists(atPath: project.rootPath)
            if !projectMissingFromDisk {
                let (result, structure) = try await indexer.index(project: project, store: store)
                guard selection == selectionGeneration, token == refreshGeneration else { return }
                projectStructure = structure
                importIssues = result.issues
                if result.imported > 0 {
                    statusMessage = "Imported \(result.imported) run\(result.imported == 1 ? "" : "s")"
                }
            }
            let rows = try await store.builds(forProjectID: project.id)
            guard selection == selectionGeneration, token == refreshGeneration else { return }
            let changed = rows != builds
            if changed { builds = rows }
            if let selectedBuild, selectedDetail?.record != selectedBuild || (changed && recentChange?.baseline.id != selectedBuild.previous(in: rows)?.id) {
                await selectBuild(selectedBuild.id)
            } else if selectedBuild == nil {
                await selectBuild(filteredBuilds.first?.id)
            }
            if (comparison != nil || (compareBaselineID != nil && compareCandidateID != nil)) && comparisonGeneration == compareToken {
                await refreshComparison()
            }
            if inspectorVisible { await refreshWorkspace() }
        } catch {
            if selection == selectionGeneration { errorMessage = error.localizedDescription }
        }
    }

    func refreshWorkspace() async {
        guard let project = selectedProject else { return }
        async let cache = cacheInspector.overview()
        let context = await git.context(for: project.rootURL)
        if selectedProjectID == project.id { gitContext = context }
        cacheOverview = await cache
    }

    func openTrendRun(_ id: UUID) async {
        section = .runs
        returningToTrend = true
        await selectBuild(id)
    }

    func taskHistory(_ path: String, run: BuildRecord) async throws -> [TaskSample] {
        try await requireStore().taskHistory(path, run: run)
    }

    func refreshCache() async {
        cacheOverview = await cacheInspector.overview()
    }

    func importIDERecents() async {
        do {
            let recents = await discovery.importIDERecents()
            for project in recents {
                if try await requireStore().project(id: project.id) == nil {
                    try await requireStore().upsertProject(project)
                }
            }
            try await reloadProjects()
            statusMessage = recents.isEmpty
                ? "No Gradle projects found in IDE recents."
                : "Imported IDE recents (\(recents.count))."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func removeProject(_ id: String) async {
        do {
            var rules = projectRules
            rules.excluded.insert(id)
            try await requireStore().updateProjects([], rules: rules, forgetting: id)
            projectRules = rules
            unreadProjects.remove(id)
            if selectedProjectID == id {
                await selectProject(nil)
            }
            try await reloadProjects()
            if selectedProjectID == nil, let first = projects.first {
                await selectProject(first.id)
            }
            statusMessage = "Removed from GradleLens (files were not deleted)."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func dismissError() {
        errorMessage = nil
    }

    var commandSeries: [CommandSeries] {
        TrendAnalyzer().commands(in: builds)
    }

    var selectedCommandOrDefault: String? {
        if let selectedCommandKey { return selectedCommandKey }
        if let selected = selectedBuild { return selected.commandKey }
        return commandSeries.first?.key
    }

    var trendSnapshot: TrendSnapshot? {
        guard let key = selectedCommandOrDefault else { return nil }
        return TrendAnalyzer().snapshot(
            in: builds.filter { trendSource == nil || $0.context.basis == trendSource },
            commandKey: key,
            range: trendRange,
            branch: trendBranch
        )
    }

    func showSection(_ next: Section) {
        guard next != section else { return }
        if next == .trends {
            showTrends(for: section == .overview ? overviewCommand : nil)
        } else {
            returningToTrend = false
            clearComparison()
            section = next
        }
    }

    func inspectRun(_ id: UUID) async {
        guard builds.contains(where: { $0.id == id }) else { return }
        clearComparison()
        returningToTrend = false
        section = .runs
        searchText = ""
        outcomeFilter = nil
        await selectBuild(id)
    }

    func compareTypical(_ insights: BuildInsights) async {
        guard let baseline = insights.representative, insights.run.projectID == selectedProjectID else { return }
        if section != .runs || selectedBuildID != insights.run.id {
            await inspectRun(insights.run.id)
        }
        guard selectedBuildID == insights.run.id, section == .runs else { return }
        compareBaselineID = baseline.id
        compareCandidateID = insights.run.id
        await refreshComparison()
    }

    func openOverviewTrends(_ command: String, day: Date? = nil) {
        showTrends(for: command)
        trendRange = overviewRange
        trendResolution = .day
        trendSelection = day
    }

    func overview() async throws -> (ProjectOverview, BuildInsights?) {
        try await requireStore().overview(history: builds, projectID: selectedProjectID ?? "",
                                          command: overviewCommand, range: overviewRange)
    }

    func insights(for record: BuildRecord) async throws -> BuildInsights? {
        try await requireStore().insights(for: record, history: builds)
    }

    func taskForFinding(_ path: String, run: BuildRecord) async throws -> ProfileTask? {
        let detail = try await requireStore().detail(for: run)
        guard selectedProjectID == run.projectID else { return nil }
        return detail.report?.tasks.first { $0.path == path }
    }

    func storageBytes() async -> Int64? { await store?.storageBytes() }

    func showTrends(for commandKey: String? = nil) {
        section = .trends
        returningToTrend = false
        clearComparison()
        if let commandKey {
            selectCommand(commandKey)
        } else if selectedCommandKey == nil {
            selectedCommandKey = selectedCommandOrDefault
        }
    }

    func selectCommand(_ key: String?) {
        trendBranch = nil
        trendSource = nil
        trendMetric = .elapsed
        trendTask = nil
        trendSelection = nil
        selectedCommandKey = key
    }

    func dashboard(for runs: [BuildRecord], resolution: TrendResolution, task: String?, profiles: Bool) async throws -> TrendDashboard {
        try await requireStore().trendDashboard(runs: runs, resolution: resolution, task: task, profiles: profiles)
    }

    func loadTrendSample() async throws {
        let sample = try await TrendSample.makeHistory()
        guard reviewMode else { return }
        store = sample
        projects = try await sample.allProjects()
        selectedProjectID = TrendSample.projectID
        builds = try await sample.builds(forProjectID: TrendSample.projectID)
        showTrends(for: TrendSample.command)
    }

    var isComparing: Bool {
        compareBaselineID != nil && compareCandidateID != nil && comparison != nil
    }

    func markForCompare(_ id: UUID) async {
        if compareBaselineID == nil {
            compareBaselineID = id
            statusMessage = "Baseline set. Choose another build to compare."
            return
        }
        if compareBaselineID == id {
            return
        }
        compareCandidateID = id
        await refreshComparison()
    }

    func compareWithPrevious() async {
        guard let current = selectedBuild, let previous = current.previous(in: builds) else {
            statusMessage = "No matching successful run. Choose a baseline from the run menu."
            return
        }
        compareBaselineID = previous.id
        compareCandidateID = current.id
        await refreshComparison()
    }

    func swapComparison() async {
        swap(&compareBaselineID, &compareCandidateID)
        await refreshComparison()
    }

    func clearComparison() {
        comparisonGeneration = UUID()
        compareBaselineID = nil
        compareCandidateID = nil
        comparison = nil
    }

    enum HelperAction: String {
        case install = "Install helper"
        case update = "Update helper"
        case reinstall = "Reinstall helper"
        case remove = "Move helper to Trash"
    }

    func manageHelper(_ action: HelperAction) {
        guard syncsProjectList else { return }
        defer { refreshCaptureStatus() }
        do {
            if action != .remove {
                try captureInstaller.syncIncludedProjects(projects.map(\.id))
                scopeError = nil
            }
            switch action {
            case .install:
                try captureInstaller.install()
            case .update, .reinstall:
                try captureInstaller.reinstall()
            case .remove:
                try captureInstaller.uninstall()
                scopeError = nil
                try captureInstaller.syncIncludedProjects([])
            }
            defaults.set(true, forKey: Self.capturePromptedKey)
            showCaptureOnboarding = false
            statusMessage = action == .remove
                ? "Moved the capture helper to Trash."
                : "Automatic task capture is up to date."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func dismissCaptureOnboarding() {
        if !reviewMode { defaults.set(true, forKey: Self.capturePromptedKey) }
        showCaptureOnboarding = false
    }

    func refreshCaptureStatus() {
        captureStatus = captureInstaller.status()
        scopeIncluded = !reviewMode && captureStatus?.matchesBundled == true
            && selectedProjectID.map(captureInstaller.includesProject) == true
    }

    private func considerCaptureOnboarding() {
        guard !reviewMode, promptsForCapture else { return }
        if captureStatus?.installed == true {
            defaults.set(true, forKey: Self.capturePromptedKey)
            return
        }
        if !defaults.bool(forKey: Self.capturePromptedKey) {
            showCaptureOnboarding = true
        }
    }

    private func refreshComparison() async {
        guard let baseID = compareBaselineID, let candID = compareCandidateID else {
            comparison = nil
            return
        }
        guard let baseRecord = builds.first(where: { $0.id == baseID }),
              let candRecord = builds.first(where: { $0.id == candID })
        else {
            comparison = nil
            return
        }
        let token = UUID()
        comparisonGeneration = token
        do {
            let store = try requireStore()
            let result = try await indexer.compare(store.detail(for: baseRecord), store.detail(for: candRecord))
            if token == comparisonGeneration { comparison = result }
        } catch {
            if token == comparisonGeneration { errorMessage = error.localizedDescription }
        }
    }

    private func reloadProjects() async throws {
        knownProjects = try await requireStore().allProjects()
        projects = knownProjects.filter { !projectRules.excluded.contains($0.id) }
        syncHelper()
    }

    @discardableResult
    private func requireStore() throws -> BuildHistoryStore {
        guard let store else {
            throw GradleLensError.database("History store is not ready.")
        }
        return store
    }
}

extension AppViewModel {
    var pendingSuggestions: Int {
        let known = Set(knownProjects.map(\.id)).union(projectRules.excluded)
        return suggestions.projects.filter { !known.contains($0.id) }.count
    }

    func previewProjects(_ rules: ProjectRules) async -> ProjectSuggestions {
        await discovery.suggestions(for: rules)
    }

    private func syncHelper() {
        guard syncsProjectList, captureInstaller.status().matchesBundled else { return }
        do {
            try captureInstaller.syncIncludedProjects(projects.map(\.id))
            scopeError = nil
        } catch {
            scopeError = "Automatic capture could not update its project list. Previous choices may still apply. " + error.localizedDescription
        }
    }

    func applyProjects(_ rules: ProjectRules, candidates: [GradleProject], included: Set<String>) async throws {
        let store = try requireStore()
        var next = rules
        var additions: [GradleProject] = []
        let known = Set(knownProjects.map(\.id))
        for project in candidates {
            if included.contains(project.id) {
                if !known.contains(project.id) { additions.append(project) }
                next.excluded.remove(project.id)
            } else {
                next.excluded.insert(project.id)
            }
        }
        let planned = (knownProjects + additions).filter { !next.excluded.contains($0.id) }
        if syncsProjectList, captureInstaller.status().matchesBundled {
            try captureInstaller.syncIncludedProjects(planned.map(\.id))
            scopeError = nil
        }
        let all: [GradleProject]
        do {
            try await store.updateProjects(additions, rules: next)
            all = try await store.allProjects()
        } catch {
            syncHelper()
            throw error
        }
        let active = all.filter { !next.excluded.contains($0.id) }
        projectRules = next
        knownProjects = all
        projects = active
        refreshCaptureStatus()
        unreadProjects.formIntersection(Set(active.map(\.id)))
        if selectedProject == nil { await selectProject(active.first?.id) }
        suggestions = ProjectSuggestions()
        statusMessage = "Watching \(active.count) project\(active.count == 1 ? "" : "s")"
    }

    func checkForUpdates(discover: Bool = true, force: Bool = false) async {
        guard !monitorBusy, !showProjectManager, !isLoading, store != nil else { return }
        monitorBusy = true
        defer { monitorBusy = false }
        do {
            let store = try requireStore()
            if discover {
                let rules = projectRules
                let result = await discovery.suggestions(for: rules)
                guard rules == projectRules, !showProjectManager, !Task.isCancelled else { return }
                suggestions = result
                if rules.includeNew {
                    let existing = Set(knownProjects.map(\.id)).union(rules.excluded)
                    let new = result.projects.filter { !existing.contains($0.id) }
                    for project in new {
                        guard rules == projectRules, !Task.isCancelled else { return }
                        try await store.upsertProject(project)
                    }
                    if !new.isEmpty {
                        try await reloadProjects()
                        if selectedProject == nil { await selectProject(projects.first?.id) }
                    }
                }
            }
            let changed = await monitor.changed(projects, force: force)
            for project in changed {
                guard !Task.isCancelled else { return }
                guard !showProjectManager, projects.contains(where: { $0.id == project.id }) else { continue }
                if selectedProjectID == project.id {
                    if !isIndexing { await refresh(automatic: true) }
                } else {
                    let (result, _) = try await indexer.index(project: project, store: store)
                    guard projects.contains(where: { $0.id == project.id }) else { continue }
                    if selectedProjectID == project.id {
                        if !isIndexing { await refresh(automatic: true) }
                    } else if result.imported > 0 {
                        unreadProjects.insert(project.id)
                    }
                }
            }
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func monitorProjects() async {
        var tick = 0
        while !Task.isCancelled {
            await checkForUpdates(discover: tick % 20 == 0, force: tick % 100 == 0)
            tick += 1
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
        }
    }
}
