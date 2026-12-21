import Foundation

public struct IndexResult: Sendable, Equatable {
    public let imported: Int
    public let skippedExisting: Int
    public let failed: Int
    public let issues: [String]
    public var examined: Int { imported + skippedExisting + failed }
}

public actor BuildIndexer {
    static let reportLocations: [(directory: String, prefix: String, ext: String)] = [
        (".gradle/gradlelens/runs", "scan-", "json"),
        ("build/reports/gradlelens", "scan-", "json"),
        ("build/reports/profile", "profile-", "html")
    ]

    private let parser: ProfileReportParser
    private let structureReader: ProjectStructureReader

    public init(parser: ProfileReportParser = ProfileReportParser(), structureReader: ProjectStructureReader = ProjectStructureReader()) {
        self.parser = parser
        self.structureReader = structureReader
    }

    public func index(
        project: GradleProject, store: BuildHistoryStore, structure: ProjectStructure? = nil
    ) async throws -> (IndexResult, ProjectStructure) {
        let resolved = try structure ?? structureReader.read(projectRoot: project.rootURL)
        var issues: [String] = []
        var imported = 0
        var skipped = 0
        let root = project.rootURL
        for (relative, prefix, ext) in Self.reportLocations {
            let directory = root.appendingPathComponent(relative)
            let files: [URL]
            do {
                files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [
                    .fileSizeKey, .contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey
                ])
            } catch CocoaError.fileReadNoSuchFile { continue }
            catch { issues.append("\(relative) · \(error.localizedDescription)"); continue }
            for file in files where file.lastPathComponent.hasPrefix(prefix) && file.pathExtension == ext {
                try Task.checkCancellation()
                do {
                    let info = try file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey])
                    guard info.isRegularFile == true, info.isSymbolicLink != true,
                          file.resolvingSymlinksInPath().path.hasPrefix(root.resolvingSymlinksInPath().path + "/"),
                          let bytes = info.fileSize, bytes <= 32 * 1024 * 1024 else {
                        throw GradleLensError.io("Expected a regular project file under 32 MB.")
                    }
                    let stamp = "\(ReportContract.indexStampVersion)/\(bytes)/\(info.contentModificationDate?.timeIntervalSince1970 ?? 0)"
                    if try await store.unchanged(path: file.path, project: project.id, stamp: stamp) {
                        skipped += 1
                        continue
                    }
                    let detail: BuildDetail
                    if ext == "json" {
                        detail = try EventParser().parse(Data(contentsOf: file), path: file.path, project: project.id)
                    } else {
                        let report = try parser.parse(fileAt: file)
                        var context = RunContext(basis: .profile)
                        context.source = .profileHTML
                        context.failedTasks = report.tasks.filter { $0.result == .failed }.map(\.path)
                        let hasConfig = !report.configuration.isEmpty
                            || (report.summary.available?.contains("Configuring Projects") == true)
                        context.coverage = EvidenceCoverage(
                            clientTiming: .missing,
                            tasks: report.tasks.isEmpty ? .empty : .observed,
                            trace: .missing,
                            configuration: hasConfig ? .observed : .missing
                        )
                        let row = BuildRecord(
                            projectID: project.id, startedAt: report.startedAt,
                            duration: report.summary.totalBuildTime, outcome: report.outcome,
                            requestedTasks: report.requestedTasks, gradleVersion: report.generator,
                            profilePath: file.path, context: context
                        )
                        detail = BuildDetail(record: row, report: report)
                    }
                    try await store.save(detail, stamp: stamp)
                    imported += 1
                } catch {
                    issues.append("\(file.lastPathComponent) · \(error.localizedDescription)")
                }
            }
        }
        return (IndexResult(imported: imported, skippedExisting: skipped, failed: issues.count, issues: issues), resolved)
    }

    public func compare(_ left: BuildDetail, _ right: BuildDetail) -> BuildComparison {
        BuildComparator().compare(baseline: left, candidate: right)
    }
}
