import Foundation

public enum DeepLinkUnavailableReason: Hashable, Sendable {
    case invalidLink(String)
    case forgottenProject(projectID: String)
    case runNotFound(runID: UUID)
    case evidenceExpired(String)
    case consoleRangeNotPermitted
    case itemNotFound(String)
    case crossProjectComparison

    public var message: String {
        switch self {
        case .invalidLink(let reason):
            reason
        case .forgottenProject(let projectID):
            "Project '\(Self.safeProjectLabel(projectID))' is forgotten or excluded. GradleLens will not reopen or re-index it."
        case .runNotFound(let runID):
            "Run \(runID.uuidString.lowercased()) is not present in local history."
        case .evidenceExpired(let reason):
            reason
        case .consoleRangeNotPermitted:
            "Console line links are disabled. Enable private diagnostics and searchable line links to open console ranges."
        case .itemNotFound(let reason):
            reason
        case .crossProjectComparison:
            "Cannot compare runs from different projects."
        }
    }

    private static func safeProjectLabel(_ projectID: String) -> String {
        let trimmed = projectID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "unknown" }
        if trimmed.hasPrefix("/") || trimmed.contains("/") {
            let name = URL(fileURLWithPath: trimmed).lastPathComponent
            return name.isEmpty || name == "/" ? "unknown" : name
        }
        return trimmed
    }
}

public enum DeepLinkResolution: Hashable, Sendable {
    case openRun(BuildRecord)
    case openComparison(baseline: BuildRecord, candidate: BuildRecord)
    case openTask(record: BuildRecord, task: ProfileTask)
    case openTest(record: BuildRecord, attempts: [TestAttemptRecord])
    case openConsoleRange(record: BuildRecord, entryID: UUID, lines: [RedactedLineLink])
    case unavailable(DeepLinkUnavailableReason)
}

public struct DeepLinkRouter: Sendable {
    public init() {}

    public func resolve(
        _ url: URL,
        historyStore: BuildHistoryStore,
        diagnosticsStore: PrivateDiagnosticsStore? = nil,
        diagnosticsPolicy: PrivateDiagnosticsPolicy = .defaultOff,
        forgottenProjectIDs: Set<String> = [],
        now: Date = .now
    ) async throws -> DeepLinkResolution {
        let target: DeepLinkTarget
        do {
            target = try DeepLink.parse(url)
        } catch let error as DeepLinkError {
            return .unavailable(.invalidLink(error.errorDescription ?? error.localizedDescription))
        }

        switch target {
        case .run(let runID):
            let record: BuildRecord
            switch try await loadPermittedRecord(
                runID: runID,
                historyStore: historyStore,
                forgottenProjectIDs: forgottenProjectIDs
            ) {
            case .found(let found):
                record = found
            case .unavailable(let reason):
                return .unavailable(reason)
            }
            return .openRun(record)

        case .comparison(let baselineID, let candidateID):
            let baseline: BuildRecord
            switch try await loadPermittedRecord(
                runID: baselineID,
                historyStore: historyStore,
                forgottenProjectIDs: forgottenProjectIDs
            ) {
            case .found(let found):
                baseline = found
            case .unavailable(let reason):
                return .unavailable(reason)
            }

            let candidate: BuildRecord
            switch try await loadPermittedRecord(
                runID: candidateID,
                historyStore: historyStore,
                forgottenProjectIDs: forgottenProjectIDs
            ) {
            case .found(let found):
                candidate = found
            case .unavailable(let reason):
                return .unavailable(reason)
            }

            guard baseline.projectID == candidate.projectID else {
                return .unavailable(.crossProjectComparison)
            }
            return .openComparison(baseline: baseline, candidate: candidate)

        case .task(let runID, let taskPath):
            let record: BuildRecord
            switch try await loadPermittedRecord(
                runID: runID,
                historyStore: historyStore,
                forgottenProjectIDs: forgottenProjectIDs
            ) {
            case .found(let found):
                record = found
            case .unavailable(let reason):
                return .unavailable(reason)
            }

            let detail = try await historyStore.detail(for: record)
            guard let report = detail.report else {
                return .unavailable(.evidenceExpired("Stored task details are no longer available for this run."))
            }
            guard let task = report.tasks.first(where: { $0.path == taskPath }) else {
                return .unavailable(.itemNotFound("Task '\(taskPath)' was not recorded in this run."))
            }
            return .openTask(record: record, task: task)

        case .test(let runID, let caseKey):
            let record: BuildRecord
            switch try await loadPermittedRecord(
                runID: runID,
                historyStore: historyStore,
                forgottenProjectIDs: forgottenProjectIDs
            ) {
            case .found(let found):
                record = found
            case .unavailable(let reason):
                return .unavailable(reason)
            }

            let detail = try await historyStore.detail(for: record)
            guard let executions = detail.report?.testExecutions else {
                return .unavailable(.evidenceExpired("Stored test results are no longer available for this run."))
            }
            let exactMatches = executions.filter { $0.caseKey == caseKey }
            if !exactMatches.isEmpty {
                return .openTest(record: record, attempts: Self.sortAttempts(exactMatches))
            }
            let legacyMatches = executions.filter { $0.legacyCaseKey == caseKey }
            guard !legacyMatches.isEmpty else {
                return .unavailable(.itemNotFound("Test case was not recorded in this run."))
            }
            guard Set(legacyMatches.map(\.caseKey)).count == 1 else {
                return .unavailable(.itemNotFound("Test link is ambiguous across multiple suites in this run."))
            }
            return .openTest(record: record, attempts: Self.sortAttempts(legacyMatches))

        case .consoleRange(let runID, let entryID, let startLine, let endLine):
            guard diagnosticsPolicy.effectiveSearchableLineLinksEnabled else {
                return .unavailable(.consoleRangeNotPermitted)
            }

            let record: BuildRecord
            switch try await loadPermittedRecord(
                runID: runID,
                historyStore: historyStore,
                forgottenProjectIDs: forgottenProjectIDs
            ) {
            case .found(let found):
                record = found
            case .unavailable(let reason):
                return .unavailable(reason)
            }

            guard let diagnosticsStore else {
                return .unavailable(.evidenceExpired("Private diagnostics storage is unavailable."))
            }

            let entries = try await diagnosticsStore.entries(forRunID: runID)
            guard let entry = entries.first(where: { $0.id == entryID && $0.runID == runID }) else {
                return .unavailable(.evidenceExpired("Diagnostic entry is missing or has been purged."))
            }
            guard diagnosticsPolicy.allows(entry.kind) else {
                return .unavailable(.consoleRangeNotPermitted)
            }
            if let expiresAt = entry.expiresAt, expiresAt < now {
                return .unavailable(.evidenceExpired("Diagnostic entry has expired."))
            }

            let lines = entry.searchableLines
                .filter { $0.lineNumber >= startLine && $0.lineNumber <= endLine }
                .sorted { $0.lineNumber < $1.lineNumber }
                .map { line in
                    RedactedLineLink(
                        entryID: line.entryID,
                        runID: line.runID,
                        kind: line.kind,
                        lineNumber: line.lineNumber,
                        lineText: DiagnosticRedactor.redactAll(line.lineText).text
                    )
                }

            guard !lines.isEmpty else {
                return .unavailable(.itemNotFound("No indexed console lines were found in range \(startLine)–\(endLine)."))
            }
            return .openConsoleRange(record: record, entryID: entry.id, lines: lines)
        }
    }

    private static func sortAttempts(_ rows: [TestAttemptRecord]) -> [TestAttemptRecord] {
        rows.sorted { lhs, rhs in
            if lhs.attempt != rhs.attempt {
                return lhs.attempt < rhs.attempt
            }
            switch (lhs.startOffset, rhs.startOffset) {
            case let (left?, right?) where left != right:
                return left < right
            default:
                return lhs.id < rhs.id
            }
        }
    }

    private enum RecordLookup {
        case found(BuildRecord)
        case unavailable(DeepLinkUnavailableReason)
    }

    private func loadPermittedRecord(
        runID: UUID,
        historyStore: BuildHistoryStore,
        forgottenProjectIDs: Set<String>
    ) async throws -> RecordLookup {
        guard let record = try await historyStore.build(id: runID) else {
            return .unavailable(.runNotFound(runID: runID))
        }
        if forgottenProjectIDs.contains(record.projectID) {
            return .unavailable(.forgottenProject(projectID: record.projectID))
        }
        let rules = try await historyStore.projectRules()
        if rules.excluded.contains(record.projectID) {
            return .unavailable(.forgottenProject(projectID: record.projectID))
        }
        let activeProjectIDs = Set(try await historyStore.allProjects().map(\.id))
        if !activeProjectIDs.contains(record.projectID) {
            return .unavailable(.forgottenProject(projectID: record.projectID))
        }
        return .found(record)
    }
}
