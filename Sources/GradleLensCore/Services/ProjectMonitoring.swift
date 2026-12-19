import Foundation

public struct ProjectRules: Codable, Equatable, Sendable {
    public var folders: [String] = []
    public var ideRecents = false
    public var includeNew = false
    public var excluded: Set<String> = []

    public init() {}
}

public struct ProjectSuggestions: Sendable {
    public var projects: [GradleProject] = []
    public var unavailable: [String] = []

    public init() {}
}

extension ProjectDiscoveryService {
    public func suggestions(
        for rules: ProjectRules,
        applicationSupport: URL = IDERecentProjectsReader.defaultApplicationSupport()
    ) -> ProjectSuggestions {
        var result = ProjectSuggestions()
        var seen = Set<String>()
        func add(_ project: GradleProject) {
            if seen.insert(project.id).inserted { result.projects.append(project) }
        }
        if rules.ideRecents {
            for project in importIDERecents(applicationSupport: applicationSupport) {
                add(project)
            }
        }
        for path in rules.folders {
            guard !Task.isCancelled else { break }
            let root = URL(fileURLWithPath: path, isDirectory: true)
            guard FileManager.default.isReadableFile(atPath: path),
                  (try? root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
                result.unavailable.append(path)
                continue
            }
            for project in scan(folder: root, options: .init(rootsOnly: true)) { add(project) }
        }
        return result
    }
}

// Directory modification dates catch atomically published reports, including the first
// report in a newly created directory. A slower full pass also catches in-place edits.
public actor ReportMonitor {
    private var observed: [String: [Date?]] = [:]

    public init() {}

    public func changed(_ projects: [GradleProject], force: Bool = false) -> [GradleProject] {
        var next: [String: [Date?]] = [:]
        var changed: [GradleProject] = []
        for project in projects {
            let dates = BuildIndexer.reportLocations.map { location -> Date? in
                let url = project.rootURL.appendingPathComponent(location.directory)
                return try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            }
            if force || observed[project.id] != dates { changed.append(project) }
            next[project.id] = dates
        }
        observed = next
        return changed
    }
}
