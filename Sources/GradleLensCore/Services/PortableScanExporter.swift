import Foundation

public struct PortableScanPreviewItem: Identifiable, Hashable, Sendable {
    public let id: String
    public let category: String
    public let included: Bool
    public let detail: String

    public init(id: String, category: String, included: Bool, detail: String) {
        self.id = id
        self.category = category
        self.included = included
        self.detail = detail
    }
}

public struct PortableScanExportPreview: Hashable, Sendable {
    public let kind: PortableScanBundle.BundleKind
    public let selection: PortableScanSelection
    public let runCount: Int
    public let estimatedBytes: Int
    public let items: [PortableScanPreviewItem]
    public let redactionsApplied: [String]
    public let exceedsMaxSize: Bool
    public let bundle: PortableScanBundle

    public init(
        kind: PortableScanBundle.BundleKind,
        selection: PortableScanSelection,
        runCount: Int,
        estimatedBytes: Int,
        items: [PortableScanPreviewItem],
        redactionsApplied: [String],
        exceedsMaxSize: Bool,
        bundle: PortableScanBundle
    ) {
        self.kind = kind
        self.selection = selection
        self.runCount = runCount
        self.estimatedBytes = estimatedBytes
        self.items = items
        self.redactionsApplied = redactionsApplied
        self.exceedsMaxSize = exceedsMaxSize
        self.bundle = bundle
    }

    public var suggestedFilename: String {
        let shortID = String(bundle.bundleID.uuidString.prefix(8)).lowercased()
        let prefix = kind == .comparison ? "gradlelens-comparison" : "gradlelens-scan"
        return "\(prefix)-\(shortID).json"
    }
}

public struct PortableScanExporter: Sendable {
    public let maxByteSize: Int

    public init(maxByteSize: Int = PortableScanBundle.maxByteSize) {
        self.maxByteSize = max(1, maxByteSize)
    }

    public func preview(
        run: BuildDetail,
        projectName: String? = nil,
        tags: [String] = [],
        trigger: String? = nil,
        selection: PortableScanSelection = .defaultSanitized
    ) throws -> PortableScanExportPreview {
        try buildPreview(
            kind: .singleRun,
            inputs: [
                RunInput(
                    detail: run,
                    projectName: projectName,
                    tags: tags,
                    trigger: trigger
                )
            ],
            selection: selection
        )
    }

    public func preview(
        baseline: BuildDetail,
        candidate: BuildDetail,
        projectName: String? = nil,
        baselineTags: [String] = [],
        candidateTags: [String] = [],
        baselineTrigger: String? = nil,
        candidateTrigger: String? = nil,
        selection: PortableScanSelection = .defaultSanitized
    ) throws -> PortableScanExportPreview {
        try buildPreview(
            kind: .comparison,
            inputs: [
                RunInput(
                    detail: baseline,
                    projectName: projectName,
                    tags: baselineTags,
                    trigger: baselineTrigger
                ),
                RunInput(
                    detail: candidate,
                    projectName: projectName,
                    tags: candidateTags,
                    trigger: candidateTrigger
                ),
            ],
            selection: selection
        )
    }

    public func exportData(from preview: PortableScanExportPreview) throws -> Data {
        let data = try Self.encodeBundle(preview.bundle)
        guard data.count <= maxByteSize else {
            let actual = ByteFormat.display(Int64(data.count))
            let limit = ByteFormat.display(Int64(maxByteSize))
            throw GradleLensError.io(
                "Portable scan bundle (\(actual)) exceeds the maximum allowed size of \(limit). Deselect optional sections such as dependency graphs or task timings and try again."
            )
        }
        return data
    }

    public func exportFile(
        from preview: PortableScanExportPreview,
        to url: URL,
        overwrite: Bool = false
    ) throws {
        let data = try exportData(from: preview)
        do {
            if overwrite {
                try data.write(to: url, options: [.atomic])
            } else {
                let fileManager = FileManager.default
                let tempURL = url.deletingLastPathComponent()
                    .appendingPathComponent(".gradlelens-export-\(UUID().uuidString).tmp")
                defer { try? fileManager.removeItem(at: tempURL) }
                try data.write(to: tempURL, options: [.atomic])
                // Hard-link atomically fails with EEXIST if url already exists, avoiding overwrite races.
                try fileManager.linkItem(at: tempURL, to: url)
            }
        } catch {
            throw GradleLensError.io("Could not write portable scan to \(url.lastPathComponent): \(error.localizedDescription)")
        }
    }

    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    // MARK: - Private helpers

    private struct RunInput {
        let detail: BuildDetail
        let projectName: String?
        let tags: [String]
        let trigger: String?
    }

    private struct SanitizationNotes {
        var strippedDirectory = false
        var sanitizedFailure = false
        var strippedFailure = false
        var strippedJDKPath = false
        var strippedHomeProjectLabel = false
        var redactedTextPattern = false
        var sanitizedProfileLabels = false
        var sanitizedTaskMetadata = false
        var sanitizedTestMetadata = false
        var sanitizedTrace = false
        var sanitizedDependencyGraphs = false
    }

    static func sanitizeBundleForImport(_ bundle: PortableScanBundle) -> PortableScanBundle {
        var notes = SanitizationNotes()
        let sanitizedRuns = bundle.runs.map { run in
            sanitizeRun(run, clearDirectory: true, notes: &notes)
        }
        return PortableScanBundle(
            schemaVersion: bundle.schemaVersion,
            bundleID: bundle.bundleID,
            exportedAt: bundle.exportedAt,
            exporterCollectorVersion: sanitizeCollectorVersion(bundle.exporterCollectorVersion),
            selection: bundle.selection,
            kind: bundle.kind,
            runs: sanitizedRuns,
            privateDiagnosticsExcluded: true
        )
    }

    private static func sanitizeCollectorVersion(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ReportContract.validCollectorVersion(trimmed) else { return ReportContract.collectorVersion }
        return trimmed
    }

    private static func sanitizeRun(
        _ run: PortableScanRun,
        clearDirectory: Bool,
        notes: inout SanitizationNotes
    ) -> PortableScanRun {
        let projectLabel = sanitizeProjectLabelStatic(run.projectLabel, notes: &notes)
        var context = sanitizeContextStatic(run.context, notes: &notes)
        if clearDirectory {
            context.directory = ""
        }
        let sanitizedReport = run.report.map { report in
            sanitizeReportStatic(
                report,
                includeTaskTimings: true,
                includeTraceMetadata: true,
                includeTestMetadata: true,
                includeDependencyGraphs: true,
                notes: &notes
            )
        }
        return PortableScanRun(
            id: run.id,
            projectLabel: projectLabel,
            startedAt: run.startedAt,
            duration: run.duration,
            outcome: run.outcome,
            requestedTasks: run.requestedTasks.compactMap {
                let cleaned = sanitizeStringStatic($0, maxLength: 200, notes: &notes)
                return cleaned.isEmpty ? nil : cleaned
            },
            gradleVersion: run.gradleVersion.map { sanitizeStringStatic($0, maxLength: 64, notes: &notes) },
            gitBranch: sanitizeOptionalStringStatic(run.gitBranch, maxLength: 160, notes: &notes),
            gitCommit: sanitizeCommitStatic(run.gitCommit, notes: &notes),
            context: context,
            report: sanitizedReport,
            tags: sanitizeTagsStatic(run.tags, notes: &notes),
            trigger: sanitizeOptionalStringStatic(run.trigger, maxLength: 80, notes: &notes)
        )
    }

    private func buildPreview(
        kind: PortableScanBundle.BundleKind,
        inputs: [RunInput],
        selection: PortableScanSelection
    ) throws -> PortableScanExportPreview {
        var notes = SanitizationNotes()
        var exportedRuns: [PortableScanRun] = []
        exportedRuns.reserveCapacity(inputs.count)

        var sourceTaskCount = 0
        var sourceTestCount = 0
        var sourceTracePropertyCount = 0
        var sourceTraceScriptCount = 0
        var sourceGraphCount = 0
        var sourceGraphEdgeCount = 0
        var sourceGitValueCount = 0
        var sourceTagCount = 0
        var sourceTriggerCount = 0

        for input in inputs {
            let detail = input.detail
            let record = detail.record
            let report = detail.report

            sourceTaskCount += report?.tasks.count ?? 0
            sourceTestCount += report?.testExecutions?.count ?? 0
            sourceTracePropertyCount += report?.trace?.properties.count ?? 0
            sourceTraceScriptCount += report?.trace?.scripts.count ?? 0
            sourceGraphCount += report?.dependencyGraphs?.count ?? 0
            sourceGraphEdgeCount += report?.dependencyGraphs?.reduce(0) { $0 + $1.edges.count } ?? 0
            if record.gitBranch?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                || record.gitCommit?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
                sourceGitValueCount += 1
            }
            sourceTagCount += input.tags.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count
            if input.trigger?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
                sourceTriggerCount += 1
            }

            let projectLabel = sanitizeProjectLabel(
                input.projectName ?? record.projectID,
                notes: &notes
            )
            let sanitizedContext = sanitizeContext(record.context, notes: &notes)
            let sanitizedReport = report.map {
                sanitizeReport($0, selection: selection, notes: &notes)
            }
            let sanitizedBranch = selection.includeGitMetadata
                ? sanitizeOptionalString(record.gitBranch, maxLength: 160, notes: &notes)
                : nil
            let sanitizedCommit = selection.includeGitMetadata
                ? sanitizeCommit(record.gitCommit, notes: &notes)
                : nil
            let sanitizedTags = selection.includeContextTags
                ? sanitizeTags(input.tags, notes: &notes)
                : []
            let sanitizedTrigger = selection.includeContextTags
                ? sanitizeOptionalString(input.trigger, maxLength: 80, notes: &notes)
                : nil

            exportedRuns.append(
                PortableScanRun(
                    id: record.id,
                    projectLabel: projectLabel,
                    startedAt: record.startedAt,
                    duration: record.duration,
                    outcome: record.outcome,
                    requestedTasks: record.requestedTasks.compactMap {
                        let cleaned = sanitizeString($0, maxLength: 200, notes: &notes)
                        return cleaned.isEmpty ? nil : cleaned
                    },
                    gradleVersion: record.gradleVersion.map { sanitizeString($0, maxLength: 64, notes: &notes) },
                    gitBranch: sanitizedBranch,
                    gitCommit: sanitizedCommit,
                    context: sanitizedContext,
                    report: sanitizedReport,
                    tags: sanitizedTags,
                    trigger: sanitizedTrigger
                )
            )
        }

        let bundle = PortableScanBundle(
            selection: selection,
            kind: kind,
            runs: exportedRuns,
            privateDiagnosticsExcluded: true
        )

        let encoded = try Self.encodeBundle(bundle)
        let estimatedBytes = encoded.count
        let exceedsMaxSize = estimatedBytes > maxByteSize

        let runWord = exportedRuns.count == 1 ? "1 run" : "\(exportedRuns.count) runs"
        let items: [PortableScanPreviewItem] = [
            PortableScanPreviewItem(
                id: "run-summaries",
                category: "Run summaries",
                included: true,
                detail: "\(runWord) · outcome, duration, requested tasks, Gradle version"
            ),
            PortableScanPreviewItem(
                id: "task-timings",
                category: "Task timings & outcomes",
                included: selection.includeTaskTimings,
                detail: selection.includeTaskTimings
                    ? "\(runWord) · \(countLabel(sourceTaskCount, singular: "task", plural: "tasks"))"
                    : "Omitted by selection — task rows will be stripped"
            ),
            PortableScanPreviewItem(
                id: "test-metadata",
                category: "Test metadata",
                included: selection.includeTestMetadata,
                detail: selection.includeTestMetadata
                    ? "\(runWord) · \(countLabel(sourceTestCount, singular: "test attempt", plural: "test attempts"))"
                    : "Omitted by selection"
            ),
            PortableScanPreviewItem(
                id: "trace-metadata",
                category: "Input & script trace",
                included: selection.includeTraceMetadata,
                detail: selection.includeTraceMetadata
                    ? "\(countLabel(sourceTracePropertyCount, singular: "property", plural: "properties")) · \(countLabel(sourceTraceScriptCount, singular: "script", plural: "scripts"))"
                    : "Omitted by default"
            ),
            PortableScanPreviewItem(
                id: "dependency-graphs",
                category: "Dependency graphs",
                included: selection.includeDependencyGraphs,
                detail: selection.includeDependencyGraphs
                    ? "\(countLabel(sourceGraphCount, singular: "graph", plural: "graphs")) · \(countLabel(sourceGraphEdgeCount, singular: "edge", plural: "edges"))"
                    : "Omitted by default"
            ),
            PortableScanPreviewItem(
                id: "git-metadata",
                category: "Git branch & commit",
                included: selection.includeGitMetadata,
                detail: selection.includeGitMetadata
                    ? (sourceGitValueCount > 0 ? "Included for \(countLabel(sourceGitValueCount, singular: "run", plural: "runs"))" : "Enabled · no Git metadata recorded")
                    : "Omitted by default"
            ),
            PortableScanPreviewItem(
                id: "context-tags",
                category: "Context tags",
                included: selection.includeContextTags,
                detail: selection.includeContextTags
                    ? "\(countLabel(sourceTagCount, singular: "tag", plural: "tags")) · \(countLabel(sourceTriggerCount, singular: "trigger", plural: "triggers"))"
                    : "Omitted by selection"
            ),
            PortableScanPreviewItem(
                id: "private-diagnostics",
                category: "Private diagnostics",
                included: false,
                detail: "Excluded — private diagnostics are never included in portable scans"
            ),
        ]

        var redactions: [String] = [
            "Absolute project paths replaced with folder basename",
            "Local scan/profile file paths removed",
            "Private diagnostics excluded",
        ]
        if notes.strippedHomeProjectLabel {
            redactions.append("User home directory path removed from project label")
        }
        if notes.strippedDirectory {
            redactions.append("Absolute or unsafe working directory paths removed")
        }
        if notes.sanitizedFailure {
            redactions.append("Failure details restricted to allowlisted exception class")
        } else if notes.strippedFailure {
            redactions.append("Unrecognized failure message removed")
        }
        if notes.strippedJDKPath {
            redactions.append("Local JDK path removed")
        }
        if !selection.includeTaskTimings {
            redactions.append("Task timings and outcomes omitted")
        }
        if !selection.includeTestMetadata {
            redactions.append("Test metadata omitted")
        }
        if !selection.includeTraceMetadata {
            redactions.append("Input and script trace omitted")
        }
        if !selection.includeDependencyGraphs {
            redactions.append("Dependency graphs omitted")
        }
        if !selection.includeGitMetadata {
            redactions.append("Git branch and commit omitted")
        }
        if !selection.includeContextTags {
            redactions.append("Context tags and triggers omitted")
        }
        if notes.sanitizedProfileLabels {
            redactions.append("Private paths or sensitive patterns redacted from profile labels")
        }
        if notes.sanitizedTaskMetadata {
            redactions.append("Private paths or sensitive patterns redacted from task metadata")
        }
        if notes.sanitizedTestMetadata {
            redactions.append("Private paths or sensitive patterns redacted from test metadata")
        }
        if notes.sanitizedTrace {
            redactions.append("Unsafe paths or sensitive names removed from trace metadata")
        }
        if notes.sanitizedDependencyGraphs {
            redactions.append("Private paths or sensitive patterns redacted from dependency graphs")
        }
        if notes.redactedTextPattern {
            redactions.append("Potential sensitive patterns or home paths redacted")
        }

        return PortableScanExportPreview(
            kind: kind,
            selection: selection,
            runCount: exportedRuns.count,
            estimatedBytes: estimatedBytes,
            items: items,
            redactionsApplied: redactions,
            exceedsMaxSize: exceedsMaxSize,
            bundle: bundle
        )
    }

    private static func encodeBundle(_ bundle: PortableScanBundle) throws -> Data {
        do {
            return try makeEncoder().encode(bundle)
        } catch {
            throw GradleLensError.io("Could not encode portable scan bundle: \(error.localizedDescription)")
        }
    }

    private func sanitizeProjectLabel(_ raw: String, notes: inout SanitizationNotes) -> String {
        Self.sanitizeProjectLabelStatic(raw, notes: &notes)
    }

    private static func sanitizeProjectLabelStatic(_ raw: String, notes: inout SanitizationNotes) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "project" }

        let normalized = trimmed.replacingOccurrences(of: "\\", with: "/")
        let home = NSHomeDirectory().replacingOccurrences(of: "\\", with: "/")

        if normalized == home {
            notes.strippedHomeProjectLabel = true
            return "project"
        }

        let trimmedTrailing = normalized.hasSuffix("/") && normalized.count > 1
            ? String(normalized.dropLast(normalized.count - normalized.lastIndex(where: { $0 != "/" }).map { normalized.distance(from: normalized.startIndex, to: $0) + 1 }!))
            : normalized

        let segments = trimmedTrailing.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        if normalized.lowercased().hasPrefix("/users/") && segments.count <= 2 {
            notes.strippedHomeProjectLabel = true
            return "project"
        }
        if normalized.lowercased().hasPrefix("/home/") && segments.count <= 2 {
            notes.strippedHomeProjectLabel = true
            return "project"
        }

        let candidate: String
        if normalized.contains("/") || normalized.hasPrefix("~") {
            candidate = segments.last ?? ""
        } else {
            candidate = normalized
        }

        let isDriveOrScheme = candidate.count == 2
            && candidate[candidate.startIndex].isLetter
            && candidate[candidate.index(after: candidate.startIndex)] == ":"
            || candidate.lowercased() == "file:"

        if candidate.isEmpty || candidate == "." || candidate == ".." || candidate.hasPrefix("~") || isDriveOrScheme {
            notes.strippedHomeProjectLabel = true
            return "project"
        }

        let redacted = redactStatic(candidate, notes: &notes)
        let cleaned = stripControlCharactersStatic(redacted)
            .replacingOccurrences(of: "/", with: "")
            .replacingOccurrences(of: "\\", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned != ".", cleaned != "..", !cleaned.hasPrefix("~") else { return "project" }
        return String(cleaned.prefix(120))
    }

    private func sanitizeContext(_ context: RunContext, notes: inout SanitizationNotes) -> RunContext {
        Self.sanitizeContextStatic(context, notes: &notes)
    }

    private static func sanitizeContextStatic(_ context: RunContext, notes: inout SanitizationNotes) -> RunContext {
        var copy = context
        copy.directory = sanitizeRelativeDirectoryStatic(context.directory, notes: &notes)

        if let rawFailure = context.failure, !rawFailure.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if let safeClass = FailureClassifier.sanitizeExceptionClass(rawFailure) {
                if safeClass != rawFailure.trimmingCharacters(in: .whitespacesAndNewlines) {
                    notes.sanitizedFailure = true
                }
                copy.failure = safeClass
            } else {
                notes.strippedFailure = true
                copy.failure = nil
            }
        } else {
            copy.failure = nil
        }

        if let jdk = context.jdk {
            let trimmed = jdk.trimmingCharacters(in: .whitespacesAndNewlines)
            if hasAbsoluteOrPrivatePathPrefix(trimmed)
                || DiagnosticRedactor.redactForPortableExport(trimmed).categories.contains(.homePath) {
                notes.strippedJDKPath = true
                copy.jdk = nil
            } else {
                copy.jdk = sanitizeOptionalStringStatic(trimmed, maxLength: 64, notes: &notes)
            }
        }

        copy.flags = context.flags.compactMap { flag in
            let cleaned = sanitizeStringStatic(flag, maxLength: 120, notes: &notes)
            return cleaned.isEmpty ? nil : cleaned
        }
        copy.exclusions = context.exclusions.compactMap { value in
            let cleaned = sanitizeStringStatic(value, maxLength: 200, notes: &notes)
            return cleaned.isEmpty ? nil : cleaned
        }
        copy.failedTasks = context.failedTasks.compactMap { value in
            let cleaned = sanitizeStringStatic(value, maxLength: 200, notes: &notes)
            return cleaned.isEmpty ? nil : cleaned
        }
        copy.collectorVersion = context.collectorVersion.flatMap {
            sanitizeOptionalStringStatic($0, maxLength: 32, notes: &notes)
        }
        return copy
    }

    private static func hasAbsoluteOrPrivatePathPrefix(_ raw: String) -> Bool {
        let normalized = raw.replacingOccurrences(of: "\\", with: "/")
        let hasWindowsDrive = normalized.count >= 2
            && normalized[normalized.startIndex].isLetter
            && normalized[normalized.index(after: normalized.startIndex)] == ":"
            && (normalized.count == 2 || normalized[normalized.index(normalized.startIndex, offsetBy: 2)] == "/")
        let lower = normalized.lowercased()
        return normalized.hasPrefix("/")
            || normalized.hasPrefix("~")
            || hasWindowsDrive
            || lower.hasPrefix("file://")
            || lower.contains("/users/")
            || lower.contains("/home/")
    }

    private func sanitizeRelativeDirectory(_ raw: String, notes: inout SanitizationNotes) -> String {
        Self.sanitizeRelativeDirectoryStatic(raw, notes: &notes)
    }

    private static func sanitizeRelativeDirectoryStatic(_ raw: String, notes: inout SanitizationNotes) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let normalized = trimmed.replacingOccurrences(of: "\\", with: "/")
        if hasAbsoluteOrPrivatePathPrefix(trimmed)
            || DiagnosticRedactor.redactForPortableExport(trimmed).categories.contains(.homePath) {
            notes.strippedDirectory = true
            return ""
        }

        let segments = normalized.split(separator: "/", omittingEmptySubsequences: true)
        if segments.contains("..") {
            notes.strippedDirectory = true
            return ""
        }

        let filtered = segments.filter { $0 != "." }.map { segment in
            stripControlCharactersStatic(redactStatic(String(segment), notes: &notes))
        }
        let joined = filtered.joined(separator: "/")
        return String(joined.prefix(240))
    }

    private func sanitizeReport(
        _ report: ProfileReport,
        selection: PortableScanSelection,
        notes: inout SanitizationNotes
    ) -> ProfileReport {
        Self.sanitizeReportStatic(
            report,
            includeTaskTimings: selection.includeTaskTimings,
            includeTraceMetadata: selection.includeTraceMetadata,
            includeTestMetadata: selection.includeTestMetadata,
            includeDependencyGraphs: selection.includeDependencyGraphs,
            notes: &notes
        )
    }

    private static func sanitizeReportStatic(
        _ report: ProfileReport,
        includeTaskTimings: Bool,
        includeTraceMetadata: Bool,
        includeTestMetadata: Bool,
        includeDependencyGraphs: Bool,
        notes: inout SanitizationNotes
    ) -> ProfileReport {
        let sanitizedSummary = sanitizeSummaryStatic(report.summary, notes: &notes)
        let configuration = sanitizeNamedDurationsStatic(report.configuration, notes: &notes)
        let dependencyResolution = sanitizeNamedDurationsStatic(report.dependencyResolution, notes: &notes)
        let artifactTransforms = sanitizeNamedDurationsStatic(report.artifactTransforms, notes: &notes)
        let projectTotals = sanitizeNamedDurationsStatic(report.projectTotals, notes: &notes)

        let tasks: [ProfileTask]
        if includeTaskTimings {
            var seenPaths: Set<String> = []
            seenPaths.reserveCapacity(report.tasks.count)
            tasks = report.tasks.map { task in
                var taskRedacted = false
                let rawPath = sanitizeStringStatic(task.path, maxLength: 240, notes: &notes, didRedact: &taskRedacted)
                let basePath = rawPath.isEmpty ? "[REDACTED_PATH]" : rawPath
                let uniquePath = disambiguateTaskPath(basePath, seen: &seenPaths)
                let rawResult = sanitizeStringStatic(task.rawResult, maxLength: 64, notes: &notes, didRedact: &taskRedacted)
                let reasons = task.reasons.map {
                    sanitizeStringStatic($0, maxLength: 240, notes: &notes, didRedact: &taskRedacted)
                }
                let changedInputs = task.changedInputs?.map {
                    sanitizeStringStatic($0, maxLength: 120, notes: &notes, didRedact: &taskRedacted)
                }
                let cacheReason = task.cacheEligibilityReason.map {
                    sanitizeStringStatic($0, maxLength: 120, notes: &notes, didRedact: &taskRedacted)
                }
                if taskRedacted {
                    notes.sanitizedTaskMetadata = true
                }
                return ProfileTask(
                    path: uniquePath,
                    duration: task.duration,
                    result: task.result,
                    rawResult: rawResult,
                    startOffset: task.startOffset,
                    reasons: reasons,
                    incremental: task.incremental,
                    changedInputs: changedInputs,
                    cacheEligibility: task.cacheEligibility,
                    cacheEligibilityReason: cacheReason
                )
            }
        } else {
            tasks = []
        }

        let testExecutions: [TestAttemptRecord]?
        if includeTestMetadata, let rawTests = report.testExecutions {
            testExecutions = rawTests.map { attempt in
                var testRedacted = false
                let taskPath = sanitizeStringStatic(attempt.taskPath, maxLength: 240, notes: &notes, didRedact: &testRedacted)
                let suiteName = sanitizeStringStatic(attempt.suiteName, maxLength: 240, notes: &notes, didRedact: &testRedacted)
                let className = sanitizeStringStatic(attempt.className, maxLength: 240, notes: &notes, didRedact: &testRedacted)
                let testName = sanitizeStringStatic(attempt.testName, maxLength: 240, notes: &notes, didRedact: &testRedacted)
                if testRedacted {
                    notes.sanitizedTestMetadata = true
                }
                return TestAttemptRecord(
                    taskPath: taskPath,
                    suiteName: suiteName,
                    className: className,
                    testName: testName,
                    attempt: attempt.attempt,
                    outcome: attempt.outcome,
                    duration: attempt.duration,
                    startOffset: attempt.startOffset,
                    failureCount: attempt.failureCount,
                    retryEvidence: attempt.retryEvidence
                )
            }
        } else {
            testExecutions = nil
        }

        let trace: BuildTrace?
        if includeTraceMetadata, let rawTrace = report.trace {
            trace = sanitizeTraceStatic(rawTrace, notes: &notes)
        } else {
            trace = nil
        }

        let dependencyGraphs: [ResolvedConfigurationGraph]?
        if includeDependencyGraphs, let rawGraphs = report.dependencyGraphs {
            dependencyGraphs = sanitizeDependencyGraphsStatic(rawGraphs, notes: &notes)
        } else {
            dependencyGraphs = nil
        }

        return ProfileReport(
            sourcePath: "",
            startedAt: report.startedAt,
            requestedTasks: report.requestedTasks.compactMap {
                let cleaned = sanitizeStringStatic($0, maxLength: 200, notes: &notes)
                return cleaned.isEmpty ? nil : cleaned
            },
            summary: sanitizedSummary,
            configuration: configuration,
            dependencyResolution: dependencyResolution,
            artifactTransforms: artifactTransforms,
            projectTotals: projectTotals,
            tasks: tasks,
            declaredOutcome: report.declaredOutcome,
            generator: report.generator.map { sanitizeStringStatic($0, maxLength: 80, notes: &notes) },
            trace: trace,
            testExecutions: testExecutions,
            dependencyGraphs: dependencyGraphs
        )
    }

    private static func disambiguateTaskPath(_ basePath: String, seen: inout Set<String>) -> String {
        if seen.insert(basePath).inserted {
            return basePath
        }
        var suffix = 2
        while true {
            let candidate = "\(String(basePath.prefix(228))) #\(suffix)"
            if seen.insert(candidate).inserted {
                return candidate
            }
            suffix += 1
        }
    }

    private static func sanitizeSummaryStatic(_ summary: ProfileSummary, notes: inout SanitizationNotes) -> ProfileSummary {
        let sanitizedAvailable = summary.available.map { names in
            Set(names.compactMap { raw -> String? in
                var didRedact = false
                let cleaned = sanitizeStringStatic(raw, maxLength: 64, notes: &notes, didRedact: &didRedact)
                if didRedact {
                    notes.sanitizedProfileLabels = true
                }
                return cleaned.isEmpty ? nil : cleaned
            })
        }
        return ProfileSummary(
            totalBuildTime: summary.totalBuildTime,
            startup: summary.startup,
            settingsAndBuildSrc: summary.settingsAndBuildSrc,
            loadingProjects: summary.loadingProjects,
            configuringProjects: summary.configuringProjects,
            artifactTransforms: summary.artifactTransforms,
            taskExecution: summary.taskExecution,
            available: sanitizedAvailable
        )
    }

    private static func sanitizeNamedDurationsStatic(
        _ entries: [NamedDuration],
        notes: inout SanitizationNotes
    ) -> [NamedDuration] {
        entries.map { entry in
            var entryRedacted = false
            let name = sanitizeStringStatic(entry.name, maxLength: 240, notes: &notes, didRedact: &entryRedacted)
            if entryRedacted {
                notes.sanitizedProfileLabels = true
            }
            return NamedDuration(name: name, duration: entry.duration)
        }
    }

    private static func sanitizeTraceStatic(_ trace: BuildTrace, notes: inout SanitizationNotes) -> BuildTrace? {
        var didSanitize = false
        let safeProperties = trace.properties.filter { raw in
            let redacted = DiagnosticRedactor.redactForPortableExport(raw)
            if redacted.count > 0 || !BuildTrace.safeName(raw) || raw.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
                didSanitize = true
                notes.redactedTextPattern = true
                return false
            }
            return true
        }

        var seenFiles: Set<String> = []
        let safeScripts = trace.scripts.compactMap { script -> BuildTrace.Script? in
            let cleanedFile = stripControlCharactersStatic(script.file).trimmingCharacters(in: .whitespacesAndNewlines)
            let fileRedacted = DiagnosticRedactor.redactForPortableExport(cleanedFile)
            let isSafeRelativeFile = cleanedFile == script.file
                && fileRedacted.count == 0
                && !hasAbsoluteOrPrivatePathPrefix(cleanedFile)
                && !cleanedFile.split(whereSeparator: { $0 == "/" || $0 == "\\" }).contains("..")
                && cleanedFile.range(of: #"^(?:[A-Za-z0-9_-]{1,80}/){0,8}(?:build|settings)\.gradle(?:\.kts)?\z"#, options: .regularExpression) != nil

            guard isSafeRelativeFile,
                  Data(base64Encoded: script.sha256)?.count == 32,
                  seenFiles.insert(cleanedFile).inserted else {
                didSanitize = true
                notes.redactedTextPattern = true
                return nil
            }

            let safeMarkers = script.markers.compactMap { marker -> BuildTrace.Marker? in
                guard (1...262_145).contains(marker.line) else {
                    didSanitize = true
                    return nil
                }
                let kindRedacted = DiagnosticRedactor.redactForPortableExport(marker.kind)
                let nameRedacted = DiagnosticRedactor.redactForPortableExport(marker.name)
                let isAllowedPropertyKind = ["gradleProperty", "hasProperty", "findProperty", "property"].contains(marker.kind)
                guard kindRedacted.count == 0,
                      nameRedacted.count == 0,
                      !marker.kind.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
                      !marker.name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                    didSanitize = true
                    notes.redactedTextPattern = true
                    return nil
                }
                if marker.isRule {
                    guard marker.name.range(of: #"^:?[A-Za-z0-9_:-]{1,120}\z"#, options: .regularExpression) != nil else {
                        didSanitize = true
                        notes.redactedTextPattern = true
                        return nil
                    }
                } else if isAllowedPropertyKind {
                    guard BuildTrace.safeName(marker.name) else {
                        didSanitize = true
                        notes.redactedTextPattern = true
                        return nil
                    }
                } else {
                    didSanitize = true
                    notes.redactedTextPattern = true
                    return nil
                }
                return BuildTrace.Marker(kind: marker.kind, name: marker.name, line: marker.line)
            }

            return BuildTrace.Script(
                file: cleanedFile,
                sha256: script.sha256,
                markers: Array(safeMarkers.prefix(128))
            )
        }

        if didSanitize {
            notes.sanitizedTrace = true
        }
        return BuildTrace(properties: Array(safeProperties.prefix(128)), scripts: Array(safeScripts.prefix(66)))
    }

    private static func sanitizeDependencyGraphsStatic(
        _ graphs: [ResolvedConfigurationGraph],
        notes: inout SanitizationNotes
    ) -> [ResolvedConfigurationGraph] {
        graphs.map { graph in
            var graphRedacted = false
            let configPath = sanitizeStringStatic(
                graph.configurationPath,
                maxLength: 240,
                notes: &notes,
                didRedact: &graphRedacted
            )
            let edges = graph.edges.map { edge in
                DependencyEdge(
                    from: sanitizeStringStatic(edge.from, maxLength: 240, notes: &notes, didRedact: &graphRedacted),
                    requested: sanitizeStringStatic(edge.requested, maxLength: 240, notes: &notes, didRedact: &graphRedacted),
                    selected: edge.selected.map {
                        sanitizeStringStatic($0, maxLength: 240, notes: &notes, didRedact: &graphRedacted)
                    },
                    conflict: edge.conflict,
                    unresolved: edge.unresolved,
                    selectionReasons: edge.selectionReasons.map {
                        sanitizeStringStatic($0, maxLength: 240, notes: &notes, didRedact: &graphRedacted)
                    }
                )
            }
            if graphRedacted {
                notes.sanitizedDependencyGraphs = true
            }
            return ResolvedConfigurationGraph(
                configurationPath: configPath,
                edges: edges,
                phase: graph.phase,
                duration: graph.duration
            )
        }
    }

    private func sanitizeCommit(_ raw: String?, notes: inout SanitizationNotes) -> String? {
        Self.sanitizeCommitStatic(raw, notes: &notes)
    }

    private static func sanitizeCommitStatic(_ raw: String?, notes: inout SanitizationNotes) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        let redacted = redactStatic(trimmed, notes: &notes)
        let cleaned = stripControlCharactersStatic(redacted)
        guard cleaned.range(of: #"^[0-9A-Fa-f]{7,64}\z"#, options: .regularExpression) != nil else {
            return sanitizeOptionalStringStatic(cleaned, maxLength: 64, notes: &notes)
        }
        return cleaned
    }

    private func sanitizeTags(_ tags: [String], notes: inout SanitizationNotes) -> [String] {
        Self.sanitizeTagsStatic(tags, notes: &notes)
    }

    private static func sanitizeTagsStatic(_ tags: [String], notes: inout SanitizationNotes) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for raw in tags {
            guard let cleaned = sanitizeOptionalStringStatic(raw, maxLength: 64, notes: &notes) else { continue }
            if seen.insert(cleaned).inserted {
                result.append(cleaned)
            }
        }
        return result
    }

    private func sanitizeOptionalString(_ raw: String?, maxLength: Int, notes: inout SanitizationNotes) -> String? {
        Self.sanitizeOptionalStringStatic(raw, maxLength: maxLength, notes: &notes)
    }

    private static func sanitizeOptionalStringStatic(_ raw: String?, maxLength: Int, notes: inout SanitizationNotes) -> String? {
        guard let raw else { return nil }
        let cleaned = sanitizeStringStatic(raw, maxLength: maxLength, notes: &notes)
        return cleaned.isEmpty ? nil : cleaned
    }

    private func sanitizeString(_ raw: String, maxLength: Int, notes: inout SanitizationNotes) -> String {
        Self.sanitizeStringStatic(raw, maxLength: maxLength, notes: &notes)
    }

    private static func sanitizeStringStatic(_ raw: String, maxLength: Int, notes: inout SanitizationNotes) -> String {
        var didRedact = false
        return sanitizeStringStatic(raw, maxLength: maxLength, notes: &notes, didRedact: &didRedact)
    }

    private static func sanitizeStringStatic(
        _ raw: String,
        maxLength: Int,
        notes: inout SanitizationNotes,
        didRedact: inout Bool
    ) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let result = DiagnosticRedactor.redactForPortableExport(trimmed)
        if result.count > 0 {
            notes.redactedTextPattern = true
            didRedact = true
        }
        return String(stripControlCharactersStatic(result.text).prefix(maxLength))
    }

    private static func redactStatic(_ text: String, notes: inout SanitizationNotes) -> String {
        let result = DiagnosticRedactor.redactForPortableExport(text)
        if result.count > 0 {
            notes.redactedTextPattern = true
        }
        return result.text
    }

    private static func stripControlCharactersStatic(_ text: String) -> String {
        String(text.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
    }

    private func countLabel(_ count: Int, singular: String, plural: String) -> String {
        count == 1 ? "1 \(singular)" : "\(count) \(plural)"
    }
}
