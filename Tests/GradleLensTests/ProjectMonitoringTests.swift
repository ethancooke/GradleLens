import Foundation
import Testing

@testable import GradleLens
@testable import GradleLensCore

@Suite("Automatic project and report discovery")
@MainActor
struct ProjectMonitoringTests {
    @Test func inclusionSurvivesRestartAndRescans() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let parent = root.appendingPathComponent("Workspace")
        let a = try makeProject(parent, "Shop")
        let b = try makeProject(parent, "Other")
        let defaultsKey = "GradleLensTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: defaultsKey))
        defer { defaults.removePersistentDomain(forName: defaultsKey) }
        let database = root.appendingPathComponent("history.sqlite")
        let store = try BuildHistoryStore(databaseURL: database)
        let installer = CaptureScriptInstaller(homeDirectory: root, environment: [:])
        func makeModel(_ store: BuildHistoryStore) -> AppViewModel {
            AppViewModel(store: store, captureInstaller: installer, promptsForCapture: false, defaults: defaults)
        }
        var rules = ProjectRules()
        rules.folders = [parent.path]
        rules.includeNew = true
        let vm = makeModel(store)
        await vm.bootstrap()
        let discovered = await vm.previewProjects(rules)
        #expect(discovered.projects.count == 2)
        try await vm.applyProjects(rules, candidates: discovered.projects, included: [a.path])
        #expect(vm.selectedProjectID == a.path)
        #expect(!installer.status().installed)
        vm.manageHelper(.install)
        #expect(installer.status().matchesBundled)
        let c = try makeProject(parent, "New Project")
        let restarted = makeModel(try BuildHistoryStore(databaseURL: database))
        await restarted.bootstrap()
        await restarted.checkForUpdates()
        #expect(Set(restarted.projects.map(\.id)) == [a.path, c.path])
        #expect(restarted.projectRules.excluded.contains(b.path))
        let list = try String(contentsOf: installer.scopeURL, encoding: .utf8)
        #expect(list.contains(c.path) && list.contains(a.path) && !list.contains(b.path))
        try report(a, "01")
        try report(b, "02")
        try report(c, "03")
        await restarted.checkForUpdates(discover: false)
        #expect(restarted.builds.count == 1)
        #expect(restarted.unreadProjects == [c.path])
        #expect(try await store.builds(forProjectID: b.path).isEmpty)
        #expect(try await store.builds(forProjectID: c.path).count == 1)
        let first = restarted.selectedBuildID
        try report(a, "04")
        await restarted.checkForUpdates(discover: false)
        #expect(restarted.selectedBuildID == first && restarted.builds.count == 2)
        try await restarted.applyProjects(restarted.projectRules, candidates: restarted.knownProjects, included: [c.path])
        #expect(restarted.selectedProjectID == c.path)
        try report(a, "05")
        await restarted.checkForUpdates(force: true)
        #expect(try await store.builds(forProjectID: a.path).count == 2)
        #expect(try !String(contentsOf: installer.scopeURL, encoding: .utf8).contains(a.path))
        await restarted.openProject(at: a)
        #expect(restarted.builds.count == 3)
        await restarted.removeProject(a.path)
        await restarted.checkForUpdates()
        #expect(!restarted.projects.contains { $0.id == a.path })
        #expect(try await store.builds(forProjectID: a.path).isEmpty)
        #expect(restarted.errorMessage == nil)
    }

    @Test func discoveryDeduplicatesIDEAndWatchFolders() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let parent = root.appendingPathComponent("workspace")
        let shop = try makeProject(parent, "Shop")
        _ = try makeProject(shop, "app")
        let external = try makeProject(root, "External")
        try FileManager.default.createSymbolicLink(at: parent.appendingPathComponent("link"), withDestinationURL: external)
        let options = root.appendingPathComponent("Google/AndroidStudio2026.1/options")
        try FileManager.default.createDirectory(at: options, withIntermediateDirectories: true)
        let xml = "<entry key=\"\(shop.path)\"></entry><entry key=\"\(external.path)\"></entry>"
        try xml.write(to: options.appendingPathComponent("recentProjects.xml"), atomically: true, encoding: .utf8)
        var rules = ProjectRules()
        rules.folders = [parent.path, root.appendingPathComponent("missing").path]
        let discovery = ProjectDiscoveryService()
        let folders = await discovery.suggestions(for: rules, applicationSupport: root)
        #expect(folders.projects.map(\.id) == [shop.path])
        #expect(folders.unavailable.count == 1)
        rules.ideRecents = true
        let both = await discovery.suggestions(for: rules, applicationSupport: root)
        #expect(both.projects.count == 2)
        #expect(Set(both.projects.map(\.id)) == [shop.path, external.path])
    }

    private func makeProject(_ root: URL, _ name: String) throws -> URL {
        let path = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        try "rootProject.name = '\(name)'".write(to: path.appendingPathComponent("settings.gradle"), atomically: true, encoding: .utf8)
        return path.resolvingSymlinksInPath()
    }

    private func report(_ project: URL, _ seconds: String) throws {
        let folder = project.appendingPathComponent("build/reports/profile")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let html = "<h2>Summary</h2><table><tr><td>Total Build Time</td><td>2s</td></tr></table>"
        try html.write(to: folder.appendingPathComponent("profile-2026-08-17-09-30-\(seconds).html"),
                       atomically: true, encoding: .utf8)
    }
}
