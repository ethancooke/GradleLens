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
                    requestedTasks: record.requestedTasks.map { sanitizeString($0, maxLength: 200, notes: &notes) },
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
        if normalized.hasPrefix("/Users/") && segments.count <= 2 {
            notes.strippedHomeProjectLabel = true
            return "project"
        }
        if normalized.hasPrefix("/home/") && segments.count <= 2 {
            notes.strippedHomeProjectLabel = true
            return "project"
        }

        let candidate: String
        if normalized.contains("/") || normalized.hasPrefix("~") {
            candidate = segments.last ?? ""
        } else {
            candidate = normalized
        }

        if candidate.isEmpty || candidate == "." || candidate == ".." || candidate.hasPrefix("~") {
            return "project"
        }

        let cleaned = stripControlCharacters(candidate)
        guard !cleaned.isEmpty else { return "project" }
        return String(cleaned.prefix(120))
    }

    private func sanitizeContext(_ context: RunContext, notes: inout SanitizationNotes) -> RunContext {
        var copy = context
        copy.directory = sanitizeRelativeDirectory(context.directory, notes: &notes)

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
            if trimmed.hasPrefix("/") || trimmed.hasPrefix("~") || trimmed.contains("/Users/") || trimmed.contains("/home/") {
                notes.strippedJDKPath = true
                copy.jdk = nil
            } else {
                copy.jdk = sanitizeOptionalString(trimmed, maxLength: 64, notes: &notes)
            }
        }

        copy.flags = context.flags.compactMap { flag in
            let redacted = redact(flag, notes: &notes)
            let cleaned = stripControlCharacters(redacted).trimmingCharacters(in: .whitespacesAndNewlines)
            return cleaned.isEmpty ? nil : String(cleaned.prefix(120))
        }
        copy.exclusions = context.exclusions.compactMap { value in
            let cleaned = sanitizeString(value, maxLength: 200, notes: &notes)
            return cleaned.isEmpty ? nil : cleaned
        }
        copy.failedTasks = context.failedTasks.compactMap { value in
            let cleaned = sanitizeString(value, maxLength: 200, notes: &notes)
            return cleaned.isEmpty ? nil : cleaned
        }
        copy.collectorVersion = context.collectorVersion.flatMap {
            sanitizeOptionalString($0, maxLength: 32, notes: &notes)
        }
        return copy
    }

    private func sanitizeRelativeDirectory(_ raw: String, notes: inout SanitizationNotes) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let normalized = trimmed.replacingOccurrences(of: "\\", with: "/")
        let hasWindowsDrive = normalized.count >= 2
            && normalized[normalized.startIndex].isLetter
            && normalized[normalized.index(after: normalized.startIndex)] == ":"

        if normalized.hasPrefix("/")
            || normalized.hasPrefix("~")
            || hasWindowsDrive
            || normalized.contains("/Users/")
            || normalized.contains("/home/") {
            notes.strippedDirectory = true
            return ""
        }

        let segments = normalized.split(separator: "/", omittingEmptySubsequences: true)
        if segments.contains("..") {
            notes.strippedDirectory = true
            return ""
        }

        let filtered = segments.filter { $0 != "." }.map { stripControlCharacters(String($0)) }
        let joined = filtered.joined(separator: "/")
        return String(joined.prefix(240))
    }

    private func sanitizeReport(
        _ report: ProfileReport,
        selection: PortableScanSelection,
        notes: inout SanitizationNotes
    ) -> ProfileReport {
        let tasks: [ProfileTask]
        if selection.includeTaskTimings {
            tasks = report.tasks.map { task in
                ProfileTask(
                    path: sanitizeString(task.path, maxLength: 240, notes: &notes),
                    duration: task.duration,
                    result: task.result,
                    rawResult: sanitizeString(task.rawResult, maxLength: 64, notes: &notes),
                    startOffset: task.startOffset,
                    reasons: task.reasons.map { sanitizeString($0, maxLength: 240, notes: &notes) },
                    incremental: task.incremental,
                    changedInputs: task.changedInputs?.map { sanitizeString($0, maxLength: 120, notes: &notes) },
                    cacheEligibility: task.cacheEligibility,
                    cacheEligibilityReason: task.cacheEligibilityReason.map {
                        sanitizeString($0, maxLength: 120, notes: &notes)
                    }
                )
            }
        } else {
            tasks = []
        }

        return ProfileReport(
            sourcePath: "",
            startedAt: report.startedAt,
            requestedTasks: report.requestedTasks.map { sanitizeString($0, maxLength: 200, notes: &notes) },
            summary: report.summary,
            configuration: report.configuration,
            dependencyResolution: report.dependencyResolution,
            artifactTransforms: report.artifactTransforms,
            projectTotals: report.projectTotals,
            tasks: tasks,
            declaredOutcome: report.declaredOutcome,
            generator: report.generator.map { sanitizeString($0, maxLength: 80, notes: &notes) },
            trace: selection.includeTraceMetadata ? report.trace : nil,
            testExecutions: selection.includeTestMetadata ? report.testExecutions : nil,
            dependencyGraphs: selection.includeDependencyGraphs ? report.dependencyGraphs : nil
        )
    }

    private func sanitizeCommit(_ raw: String?, notes: inout SanitizationNotes) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        let redacted = redact(trimmed, notes: &notes)
        let cleaned = stripControlCharacters(redacted)
        guard cleaned.range(of: #"^[0-9A-Fa-f]{7,64}\z"#, options: .regularExpression) != nil else {
            return sanitizeOptionalString(cleaned, maxLength: 64, notes: &notes)
        }
        return cleaned
    }

    private func sanitizeTags(_ tags: [String], notes: inout SanitizationNotes) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for raw in tags {
            guard let cleaned = sanitizeOptionalString(raw, maxLength: 64, notes: &notes) else { continue }
            if seen.insert(cleaned).inserted {
                result.append(cleaned)
            }
        }
        return result
    }

    private func sanitizeOptionalString(_ raw: String?, maxLength: Int, notes: inout SanitizationNotes) -> String? {
        guard let raw else { return nil }
        let cleaned = sanitizeString(raw, maxLength: maxLength, notes: &notes)
        return cleaned.isEmpty ? nil : cleaned
    }

    private func sanitizeString(_ raw: String, maxLength: Int, notes: inout SanitizationNotes) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let redacted = redact(trimmed, notes: &notes)
        return String(stripControlCharacters(redacted).prefix(maxLength))
    }

    private func redact(_ text: String, notes: inout SanitizationNotes) -> String {
        let result = DiagnosticRedactor.redactAll(text)
        if result.count > 0 {
            notes.redactedTextPattern = true
        }
        return result.text
    }

    private func stripControlCharacters(_ text: String) -> String {
        String(text.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
    }

    private func countLabel(_ count: Int, singular: String, plural: String) -> String {
        count == 1 ? "1 \(singular)" : "\(count) \(plural)"
    }
}
