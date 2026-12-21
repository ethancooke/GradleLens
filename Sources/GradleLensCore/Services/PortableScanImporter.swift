import Darwin
import Foundation

public enum ImportedScanError: Error, LocalizedError, Equatable, Sendable {
    case exceedsSizeLimit(bytes: Int, limit: Int)
    case unsupportedSchemaVersion(Int)
    case malformedBundle(String)
    case invalidRunData(String)
    case unsafeContent(String)

    public var errorDescription: String? {
        switch self {
        case .exceedsSizeLimit(let bytes, let limit):
            "Shared scan exceeds the maximum allowed size (\(ByteFormat.display(Int64(bytes))) > \(ByteFormat.display(Int64(limit))))."
        case .unsupportedSchemaVersion(let version):
            "Unsupported shared scan schema version \(version). Expected version \(PortableScanBundle.currentSchemaVersion)."
        case .malformedBundle(let detail):
            "Malformed shared scan bundle: \(detail)"
        case .invalidRunData(let detail):
            "Invalid shared scan run data: \(detail)"
        case .unsafeContent(let detail):
            "Rejected unsafe shared scan content: \(detail)"
        }
    }
}

public struct ImportedScanWorkspace: Identifiable, Hashable, Sendable {
    public static let isolatedProjectPrefix = "imported://"
    public static let importedFlag = "imported scan"
    public static let isolationBannerNotice =
        "Shared scan (read-only) · Isolated from your local project baselines and history. Local files are not accessed."

    public let id: UUID
    public let bundle: PortableScanBundle
    public let isImportedSharedScan: Bool
    public let isolatedProjectID: String
    public let details: [BuildDetail]
    public let comparison: BuildComparison?
    public let isolationNotice: String

    public var isExcludedFromLocalBaselines: Bool { true }

    public init(bundle: PortableScanBundle) {
        let sanitizedBundle = PortableScanExporter.sanitizeBundleForImport(bundle)
        let isolatedID = Self.isolatedProjectPrefix + sanitizedBundle.bundleID.uuidString.lowercased()
        let converted = sanitizedBundle.runs.map { run -> BuildDetail in
            var context = run.context
            context.directory = ""
            if !context.flags.contains(Self.importedFlag) {
                context.flags.append(Self.importedFlag)
            }
            let record = BuildRecord(
                id: run.id,
                projectID: isolatedID,
                startedAt: run.startedAt,
                duration: run.duration,
                outcome: run.outcome,
                requestedTasks: run.requestedTasks,
                gradleVersion: run.gradleVersion,
                profilePath: nil,
                scanPath: nil,
                gitBranch: run.gitBranch,
                gitCommit: run.gitCommit,
                importedAt: sanitizedBundle.exportedAt,
                context: context
            )
            let sanitizedReport = run.report.map { report in
                ProfileReport(
                    sourcePath: "",
                    startedAt: report.startedAt,
                    requestedTasks: report.requestedTasks,
                    summary: report.summary,
                    configuration: report.configuration,
                    dependencyResolution: report.dependencyResolution,
                    artifactTransforms: report.artifactTransforms,
                    projectTotals: report.projectTotals,
                    tasks: report.tasks,
                    declaredOutcome: report.declaredOutcome,
                    generator: report.generator,
                    trace: report.trace,
                    testExecutions: report.testExecutions,
                    dependencyGraphs: report.dependencyGraphs
                )
            }
            return BuildDetail(record: record, report: sanitizedReport, scan: nil)
        }

        self.id = sanitizedBundle.bundleID
        self.bundle = sanitizedBundle
        self.isImportedSharedScan = true
        self.isolatedProjectID = isolatedID
        self.details = converted
        self.isolationNotice = Self.isolationBannerNotice
        if sanitizedBundle.kind == .comparison, converted.count == 2 {
            self.comparison = BuildComparator().compare(baseline: converted[0], candidate: converted[1])
        } else {
            self.comparison = nil
        }
    }

    public static func isImported(projectID: String) -> Bool {
        projectID.hasPrefix(isolatedProjectPrefix)
    }

    public static func isImported(_ record: BuildRecord) -> Bool {
        isImported(projectID: record.projectID)
    }

    public static func excludeImported(from records: [BuildRecord]) -> [BuildRecord] {
        records.filter { !isImported($0) }
    }
}

public struct PortableScanImporter: Sendable {
    public static let maxDuration: TimeInterval = 1e9
    public static let maxProjectLabelLength = 128
    public static let maxTasksPerRun = 100_000
    public static let maxTestExecutionsPerRun = 20_000
    public static let maxDependencyGraphsPerRun = 256
    public static let maxTagsPerRun = 32
    public static let maxTagLength = 64
    public static let maxRequestedTasksPerRun = 1_024
    public static let maxFlagsPerRun = 256
    public static let maxExclusionsPerRun = 256
    public static let maxFailedTasksPerRun = 1_024
    public static let maxWorkers = 10_000
    public static let maxShortFieldLength = 256
    public static let maxTaskPathLength = 1_024
    public static let maxFailureMessageLength = 4_096

    private struct SchemaHeader: Decodable {
        let schemaVersion: Int
    }

    public init() {}

    public func importFile(at url: URL) throws -> ImportedScanWorkspace {
        guard url.isFileURL else {
            throw ImportedScanError.unsafeContent("Only local file URLs can be imported.")
        }
        let path = url.path
        guard !path.isEmpty, !path.contains("\0") else {
            throw ImportedScanError.unsafeContent("Invalid file path.")
        }

        var linkStat = stat()
        guard lstat(path, &linkStat) == 0 else {
            throw ImportedScanError.malformedBundle(
                "Unable to inspect scan file: \(String(cString: strerror(errno)))"
            )
        }
        let linkType = linkStat.st_mode & S_IFMT
        if linkType == S_IFLNK {
            throw ImportedScanError.unsafeContent("Refused to import a symbolic link.")
        }
        if linkType != S_IFREG {
            throw ImportedScanError.unsafeContent("Refused to import a non-regular file.")
        }
        if linkStat.st_size > Int64(PortableScanBundle.maxByteSize) {
            throw ImportedScanError.exceedsSizeLimit(
                bytes: Int(min(linkStat.st_size, Int64(Int.max))),
                limit: PortableScanBundle.maxByteSize
            )
        }

        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 {
            if errno == ELOOP {
                throw ImportedScanError.unsafeContent("Refused to import a symbolic link.")
            }
            throw ImportedScanError.malformedBundle(
                "Unable to open scan file: \(String(cString: strerror(errno)))"
            )
        }
        defer { close(fd) }

        var fileStat = stat()
        guard fstat(fd, &fileStat) == 0 else {
            throw ImportedScanError.malformedBundle("Unable to inspect open scan file.")
        }
        if (fileStat.st_mode & S_IFMT) != S_IFREG {
            throw ImportedScanError.unsafeContent("Refused to import a non-regular file.")
        }
        if fileStat.st_size > Int64(PortableScanBundle.maxByteSize) {
            throw ImportedScanError.exceedsSizeLimit(
                bytes: Int(min(fileStat.st_size, Int64(Int.max))),
                limit: PortableScanBundle.maxByteSize
            )
        }

        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        let data: Data
        do {
            data = try handle.read(upToCount: PortableScanBundle.maxByteSize + 1) ?? Data()
        } catch {
            throw ImportedScanError.malformedBundle("Unable to read scan file: \(error.localizedDescription)")
        }
        if data.count > PortableScanBundle.maxByteSize {
            throw ImportedScanError.exceedsSizeLimit(bytes: data.count, limit: PortableScanBundle.maxByteSize)
        }
        return try importData(data)
    }

    public func importData(_ data: Data) throws -> ImportedScanWorkspace {
        guard !data.isEmpty else {
            throw ImportedScanError.malformedBundle("Bundle data is empty.")
        }
        guard data.count <= PortableScanBundle.maxByteSize else {
            throw ImportedScanError.exceedsSizeLimit(bytes: data.count, limit: PortableScanBundle.maxByteSize)
        }

        let header: SchemaHeader
        do {
            header = try JSONDecoder().decode(SchemaHeader.self, from: data)
        } catch {
            throw ImportedScanError.malformedBundle("Missing or invalid schemaVersion header.")
        }

        guard header.schemaVersion == PortableScanBundle.currentSchemaVersion else {
            throw ImportedScanError.unsupportedSchemaVersion(header.schemaVersion)
        }

        let bundle: PortableScanBundle
        do {
            bundle = try Self.makeDecoder().decode(PortableScanBundle.self, from: data)
        } catch {
            throw ImportedScanError.malformedBundle(error.localizedDescription)
        }

        guard bundle.schemaVersion == PortableScanBundle.currentSchemaVersion else {
            throw ImportedScanError.unsupportedSchemaVersion(bundle.schemaVersion)
        }

        try validate(bundle)
        return ImportedScanWorkspace(bundle: bundle)
    }

    private func validate(_ bundle: PortableScanBundle) throws {
        guard ReportContract.validCollectorVersion(bundle.exporterCollectorVersion) else {
            throw ImportedScanError.invalidRunData("Invalid exporter collector version.")
        }

        switch bundle.kind {
        case .singleRun:
            guard bundle.runs.count == 1 else {
                throw ImportedScanError.invalidRunData(
                    "Single-run bundle must contain exactly 1 run (found \(bundle.runs.count))."
                )
            }
        case .comparison:
            guard bundle.runs.count == 2 else {
                throw ImportedScanError.invalidRunData(
                    "Comparison bundle must contain exactly 2 runs (found \(bundle.runs.count))."
                )
            }
        }

        var seenRunIDs = Set<UUID>()
        for run in bundle.runs {
            guard seenRunIDs.insert(run.id).inserted else {
                throw ImportedScanError.invalidRunData("Bundle contains duplicate run identifiers.")
            }
            try validate(run)
        }
    }

    private func validate(_ run: PortableScanRun) throws {
        try validateProjectLabel(run.projectLabel)
        try validateDuration(run.duration, label: "run duration")
        try validateShortString(run.gradleVersion, label: "Gradle version")
        try validateShortString(run.gitBranch, label: "Git branch")
        try validateShortString(run.gitCommit, label: "Git commit")
        try validateShortString(run.trigger, label: "build trigger")

        guard run.requestedTasks.count <= Self.maxRequestedTasksPerRun else {
            throw ImportedScanError.invalidRunData("Run exceeds maximum requested task count.")
        }
        for task in run.requestedTasks {
            try validateTaskString(task, label: "requested task")
        }

        guard run.tags.count <= Self.maxTagsPerRun else {
            throw ImportedScanError.invalidRunData("Run exceeds maximum tag count (\(Self.maxTagsPerRun)).")
        }
        for tag in run.tags {
            guard tag.count <= Self.maxTagLength, !Self.containsControlCharacters(tag) else {
                throw ImportedScanError.invalidRunData("Invalid tag value.")
            }
        }

        try validate(run.context)
        if let report = run.report {
            try validate(report)
        }
    }

    private func validateProjectLabel(_ label: String) throws {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ImportedScanError.invalidRunData("Project label must not be empty.")
        }
        guard label.count <= Self.maxProjectLabelLength else {
            throw ImportedScanError.invalidRunData(
                "Project label exceeds maximum length (\(Self.maxProjectLabelLength))."
            )
        }
        if Self.containsControlCharacters(label)
            || label.contains("/")
            || label.contains("\\")
            || label.contains("..")
            || trimmed.hasPrefix("~")
        {
            throw ImportedScanError.unsafeContent("Project label contains disallowed path or control characters.")
        }
    }

    private func validate(_ context: RunContext) throws {
        try validateRelativeDirectory(context.directory)
        try validateShortString(context.jdk, label: "JDK version")
        try validateShortString(context.collectorVersion, label: "collector version")

        if let workers = context.workers, !(1...Self.maxWorkers).contains(workers) {
            throw ImportedScanError.invalidRunData("Worker count must be between 1 and \(Self.maxWorkers).")
        }
        guard context.flags.count <= Self.maxFlagsPerRun else {
            throw ImportedScanError.invalidRunData("Run exceeds maximum flag count.")
        }
        for flag in context.flags {
            guard flag.count <= Self.maxShortFieldLength, !Self.containsControlCharacters(flag) else {
                throw ImportedScanError.invalidRunData("Invalid flag value.")
            }
        }
        guard context.exclusions.count <= Self.maxExclusionsPerRun else {
            throw ImportedScanError.invalidRunData("Run exceeds maximum exclusion count.")
        }
        for exclusion in context.exclusions {
            try validateTaskString(exclusion, label: "excluded task")
        }
        guard context.failedTasks.count <= Self.maxFailedTasksPerRun else {
            throw ImportedScanError.invalidRunData("Run exceeds maximum failed task count.")
        }
        for failed in context.failedTasks {
            try validateTaskString(failed, label: "failed task")
        }
        if let failure = context.failure {
            guard failure.count <= Self.maxFailureMessageLength, !Self.containsControlCharacters(failure) else {
                throw ImportedScanError.invalidRunData("Invalid failure summary text.")
            }
        }
    }

    private func validateRelativeDirectory(_ directory: String) throws {
        guard !directory.isEmpty else { return }
        if Self.containsControlCharacters(directory)
            || directory.hasPrefix("/")
            || directory.hasPrefix("\\")
            || directory.hasPrefix("~")
            || directory.range(of: #"^[A-Za-z]:[\\/]"#, options: .regularExpression) != nil
        {
            throw ImportedScanError.unsafeContent("Working directory must be relative and free of control characters.")
        }
        let segments = directory.split(whereSeparator: { $0 == "/" || $0 == "\\" })
        if segments.contains("..") {
            throw ImportedScanError.unsafeContent("Working directory must not contain path traversal segments.")
        }
    }

    private func validate(_ report: ProfileReport) throws {
        try validateDuration(report.summary.totalBuildTime, label: "profile total duration")
        try validateDuration(report.summary.startup, label: "startup duration")
        try validateDuration(report.summary.settingsAndBuildSrc, label: "settings and buildSrc duration")
        try validateDuration(report.summary.loadingProjects, label: "loading projects duration")
        try validateDuration(report.summary.configuringProjects, label: "configuring projects duration")
        try validateDuration(report.summary.artifactTransforms, label: "artifact transforms duration")
        try validateDuration(report.summary.taskExecution, label: "task execution duration")
        if let available = report.summary.available {
            for label in available where Self.containsControlCharacters(label) {
                throw ImportedScanError.unsafeContent("Profile summary phase contains control characters.")
            }
        }
        try validateShortString(report.generator, label: "report generator")
        for task in report.requestedTasks {
            try validateTaskString(task, label: "report requested task")
        }
        for entry in report.configuration + report.dependencyResolution + report.artifactTransforms + report.projectTotals {
            try validateDuration(entry.duration, label: "profile entry duration")
            guard !Self.containsControlCharacters(entry.name) else {
                throw ImportedScanError.unsafeContent("Profile entry label contains control characters.")
            }
        }

        guard report.tasks.count <= Self.maxTasksPerRun else {
            throw ImportedScanError.invalidRunData(
                "Report exceeds maximum task count (\(Self.maxTasksPerRun))."
            )
        }
        var seenTaskPaths = Set<String>()
        seenTaskPaths.reserveCapacity(report.tasks.count)
        for task in report.tasks {
            guard !task.path.isEmpty,
                  task.path.count <= Self.maxTaskPathLength,
                  !Self.containsControlCharacters(task.path)
            else {
                throw ImportedScanError.invalidRunData("Task path must be non-empty and free of control characters.")
            }
            guard !Self.containsControlCharacters(task.rawResult),
                  task.reasons.allSatisfy({ !Self.containsControlCharacters($0) }),
                  (task.changedInputs ?? []).allSatisfy({ !Self.containsControlCharacters($0) }),
                  task.cacheEligibilityReason.map({ !Self.containsControlCharacters($0) }) ?? true
            else {
                throw ImportedScanError.unsafeContent("Task metadata contains control characters.")
            }
            guard seenTaskPaths.insert(task.path).inserted else {
                throw ImportedScanError.invalidRunData("Report contains duplicate task path \(task.path).")
            }
            try validateDuration(task.duration, label: "task duration")
            if let offset = task.startOffset {
                try validateDuration(offset, label: "task start offset")
            }
        }

        if let trace = report.trace {
            for property in trace.properties where Self.containsControlCharacters(property) {
                throw ImportedScanError.unsafeContent("Trace property contains control characters.")
            }
            for script in trace.scripts {
                guard !Self.containsControlCharacters(script.file) else {
                    throw ImportedScanError.unsafeContent("Trace script path contains control characters.")
                }
                for marker in script.markers {
                    guard !Self.containsControlCharacters(marker.kind),
                          !Self.containsControlCharacters(marker.name)
                    else {
                        throw ImportedScanError.unsafeContent("Trace marker contains control characters.")
                    }
                }
            }
        }

        if let tests = report.testExecutions {
            guard tests.count <= Self.maxTestExecutionsPerRun else {
                throw ImportedScanError.invalidRunData(
                    "Report exceeds maximum test execution count (\(Self.maxTestExecutionsPerRun))."
                )
            }
            for test in tests {
                try validateDuration(test.duration, label: "test duration")
                if let offset = test.startOffset {
                    try validateDuration(offset, label: "test start offset")
                }
                guard test.attempt >= 1, test.failureCount >= 0 else {
                    throw ImportedScanError.invalidRunData("Invalid test attempt or failure count.")
                }
                guard !Self.containsControlCharacters(test.taskPath),
                      !Self.containsControlCharacters(test.suiteName),
                      !Self.containsControlCharacters(test.className),
                      !Self.containsControlCharacters(test.testName)
                else {
                    throw ImportedScanError.unsafeContent("Test record contains control characters.")
                }
            }
        }

        if let graphs = report.dependencyGraphs {
            guard graphs.count <= Self.maxDependencyGraphsPerRun else {
                throw ImportedScanError.invalidRunData(
                    "Report exceeds maximum dependency graph count (\(Self.maxDependencyGraphsPerRun))."
                )
            }
            for graph in graphs {
                guard !Self.containsControlCharacters(graph.configurationPath) else {
                    throw ImportedScanError.unsafeContent("Dependency configuration path contains control characters.")
                }
                if let duration = graph.duration {
                    try validateDuration(duration, label: "dependency resolution duration")
                }
                for edge in graph.edges {
                    guard !Self.containsControlCharacters(edge.from),
                          !Self.containsControlCharacters(edge.requested),
                          edge.selected.map({ !Self.containsControlCharacters($0) }) ?? true,
                          edge.selectionReasons.allSatisfy({ !Self.containsControlCharacters($0) })
                    else {
                        throw ImportedScanError.unsafeContent("Dependency edge contains control characters.")
                    }
                }
            }
        }
    }

    private func validateDuration(_ value: TimeInterval, label: String) throws {
        guard value.isFinite, value >= 0, value < Self.maxDuration else {
            throw ImportedScanError.invalidRunData("Invalid \(label).")
        }
    }

    private func validateShortString(_ value: String?, label: String) throws {
        guard let value else { return }
        guard value.count <= Self.maxShortFieldLength, !Self.containsControlCharacters(value) else {
            throw ImportedScanError.invalidRunData("Invalid \(label).")
        }
    }

    private func validateTaskString(_ value: String, label: String) throws {
        guard !value.isEmpty, value.count <= Self.maxTaskPathLength, !Self.containsControlCharacters(value) else {
            throw ImportedScanError.invalidRunData("Invalid \(label).")
        }
    }

    private static func containsControlCharacters(_ string: String) -> Bool {
        string.unicodeScalars.contains { scalar in
            scalar.value < 0x20 || scalar.value == 0x7F
        }
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            if let timestamp = try? container.decode(Double.self) {
                guard timestamp.isFinite else {
                    throw DecodingError.dataCorruptedError(
                        in: container,
                        debugDescription: "Date timestamp must be finite."
                    )
                }
                return Date(timeIntervalSinceReferenceDate: timestamp)
            }
            let raw = try container.decode(String.self)
            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let basic = ISO8601DateFormatter()
            basic.formatOptions = [.withInternetDateTime]
            if let date = fractional.date(from: raw) ?? basic.date(from: raw) {
                return date
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid date value.")
        }
        return decoder
    }
}
