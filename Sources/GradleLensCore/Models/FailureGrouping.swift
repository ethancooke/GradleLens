import Foundation

public enum FailureCategory: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    case compilation
    case configuration
    case taskSelection
    case testFailure
    case dependencyResolution
    case executionOther
    case unknown

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .compilation: "Compilation failure"
        case .configuration: "Configuration failure"
        case .taskSelection: "Task selection failure"
        case .testFailure: "Test failure"
        case .dependencyResolution: "Dependency resolution failure"
        case .executionOther: "Task execution failure"
        case .unknown: "Unknown failure"
        }
    }

    public var shortName: String {
        switch self {
        case .compilation: "Compilation"
        case .configuration: "Configuration"
        case .taskSelection: "Task selection"
        case .testFailure: "Test failure"
        case .dependencyResolution: "Dependency resolution"
        case .executionOther: "Task execution"
        case .unknown: "Unknown"
        }
    }
}

public struct FailureSignature: Hashable, Codable, Sendable {
    public let category: FailureCategory
    public let fingerprint: String
    public let title: String
    public let taskPath: String?
    public let testCaseKey: String?
    public let exceptionClass: String?
    public let location: SourceLocation?

    public init(
        category: FailureCategory,
        fingerprint: String,
        title: String,
        taskPath: String? = nil,
        testCaseKey: String? = nil,
        exceptionClass: String? = nil,
        location: SourceLocation? = nil
    ) {
        self.category = category
        self.fingerprint = fingerprint
        self.title = title
        self.taskPath = taskPath
        self.testCaseKey = testCaseKey
        self.exceptionClass = exceptionClass.flatMap { FailureClassifier.sanitizeExceptionClass($0) }
        self.location = location
    }
}

public struct FailureGroup: Identifiable, Hashable, Sendable {
    public var id: String { signature.fingerprint }
    public let signature: FailureSignature
    public let occurrenceCount: Int
    public let firstSeen: Date
    public let lastSeen: Date
    public let firstSeenRunID: UUID
    public let latestRunID: UUID
    public let runIDs: [UUID]
    public let lastMatchingSuccess: BuildRecord?
    public let comparisonNote: String

    public init(
        signature: FailureSignature,
        occurrenceCount: Int,
        firstSeen: Date,
        lastSeen: Date,
        firstSeenRunID: UUID,
        latestRunID: UUID,
        runIDs: [UUID],
        lastMatchingSuccess: BuildRecord?,
        comparisonNote: String
    ) {
        self.signature = signature
        self.occurrenceCount = occurrenceCount
        self.firstSeen = firstSeen
        self.lastSeen = lastSeen
        self.firstSeenRunID = firstSeenRunID
        self.latestRunID = latestRunID
        self.runIDs = runIDs
        self.lastMatchingSuccess = lastMatchingSuccess
        self.comparisonNote = comparisonNote
    }
}

public enum FailureClassifier: Sendable {
    private static let taskSelectionExceptions: Set<String> = [
        "TaskSelectionException",
        "UnknownTaskException",
    ]

    private static let configurationExceptions: Set<String> = [
        "GradleScriptException",
        "LocationAwareException",
        "ProjectConfigurationException",
        "InvalidUserCodeException",
        "PluginApplicationException",
    ]

    private static let dependencyExceptions: Set<String> = [
        "ResolveException",
        "ModuleVersionNotFoundException",
        "ArtifactResolveException",
        "DependencyVerificationException",
    ]

    private static let compilationExceptions: Set<String> = [
        "CompilationFailedException",
    ]

    private static let allowlistedExceptions: Set<String> = taskSelectionExceptions
        .union(configurationExceptions)
        .union(dependencyExceptions)
        .union(compilationExceptions)

    private static let sensitiveExactFilenames: Set<String> = [
        "id_rsa",
        "id_ed25519",
        "id_dsa",
        "id_ecdsa",
        "local.properties",
        "shadow",
        "passwd",
        "credentials",
        "credentials.json",
        "credentials.xml",
        "secrets.properties",
        "secrets.yaml",
        "secrets.yml",
        "secrets.json",
    ]

    private static let sensitiveExtensions: Set<String> = [
        "keystore",
        "jks",
        "pem",
        "p12",
        "p8",
        "pfx",
        "key",
        "netrc",
        "npmrc",
        "pypirc",
    ]

    private static let sensitiveSubstrings = [
        "passwd",
        "password",
        "credential",
        "secret",
        "private_key",
        "api_key",
        "apikey",
        "auth_token",
        "access_token",
        "bearer",
    ]

    public static func sanitizeExceptionClass(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if allowlistedExceptions.contains(trimmed) {
            return trimmed
        }
        guard trimmed.range(of: #"^[A-Za-z_][A-Za-z0-9_.$]*$"#, options: .regularExpression) != nil else {
            return nil
        }
        let simpleName = trimmed.split(separator: ".").last.map(String.init) ?? trimmed
        return allowlistedExceptions.contains(simpleName) ? simpleName : nil
    }

    public static func classify(detail: BuildDetail, sourceLocation: SourceLocation? = nil) -> [FailureSignature] {
        guard detail.record.outcome == .failed else { return [] }

        let context = detail.record.context
        let safeException = sanitizeExceptionClass(context.failure)
        let failedTasks = uniqueFailedTasks(from: detail)

        // 1. Task selection
        if let safeException, taskSelectionExceptions.contains(safeException) {
            let signature = makeSignature(
                category: .taskSelection,
                title: "\(safeException) · Task selection",
                exceptionClass: safeException,
                location: sourceLocation
            )
            return [signature]
        }

        // 2. Configuration
        if context.scriptFailed == true
            || (safeException.map(configurationExceptions.contains) == true && failedTasks.isEmpty) {
            let title: String
            if let sourceLocation {
                title = "\(sourceLocation.relativePath) · Configuration failure"
            } else if let safeException {
                title = "\(safeException) · Configuration failure"
            } else {
                title = FailureCategory.configuration.displayName
            }
            let signature = makeSignature(
                category: .configuration,
                title: title,
                exceptionClass: safeException,
                location: sourceLocation
            )
            return [signature]
        }

        // 3. Dependency resolution
        if let safeException, dependencyExceptions.contains(safeException) {
            if failedTasks.isEmpty {
                return [
                    makeSignature(
                        category: .dependencyResolution,
                        title: "\(safeException) · Dependency resolution failure",
                        exceptionClass: safeException,
                        location: sourceLocation
                    )
                ]
            }
            let singleTask = failedTasks.count == 1
            return failedTasks.map { taskPath in
                makeSignature(
                    category: .dependencyResolution,
                    title: "\(taskPath) · Dependency resolution failure",
                    taskPath: taskPath,
                    exceptionClass: safeException,
                    location: singleTask ? sourceLocation : nil
                )
            }
        }

        var signatures: [FailureSignature] = []
        var testTasksWithRecords: Set<String> = []

        let executions = detail.report?.testExecutions ?? []
        let suitesByLegacyKey = Dictionary(grouping: executions, by: \.legacyCaseKey)
            .mapValues { Set($0.map(\.suiteName)) }

        // 4. Test failure (live test executions whose final outcome failed, including ambiguous repeats)
        let failingTests = finalFailingTests(in: detail.report?.testExecutions)
        let attachTestLocation = failingTests.count == 1 && failedTasks.count <= 1
        for test in failingTests {
            testTasksWithRecords.insert(test.taskPath)
            let shortClass = shortClassName(test.className)
            let methodLabel = shortClass.isEmpty ? test.testName : "\(shortClass).\(test.testName)"
            let hasMultipleSuites = (suitesByLegacyKey[test.legacyCaseKey]?.count ?? 0) > 1
            let testLabel = hasMultipleSuites && !test.suiteName.isEmpty
                ? "\(test.suiteName) · \(methodLabel)"
                : methodLabel
            signatures.append(
                makeSignature(
                    category: .testFailure,
                    title: "\(test.taskPath) · \(testLabel)",
                    taskPath: test.taskPath,
                    testCaseKey: test.caseKey,
                    exceptionClass: safeException,
                    location: attachTestLocation ? sourceLocation : nil
                )
            )
        }

        // 4b/5/6. Task-level classification for remaining failed tasks
        let singleTask = failedTasks.count == 1 && signatures.isEmpty
        for taskPath in failedTasks {
            let leaf = taskLeafName(taskPath)
            let isCompile = leaf.localizedCaseInsensitiveContains("compile")
            let isTest = !isCompile && leaf.localizedCaseInsensitiveContains("test")

            if isTest {
                if testTasksWithRecords.contains(taskPath) {
                    continue
                }
                signatures.append(
                    makeSignature(
                        category: .testFailure,
                        title: "\(taskPath) · Test failure",
                        taskPath: taskPath,
                        exceptionClass: safeException,
                        location: singleTask ? sourceLocation : nil
                    )
                )
            } else if isCompile {
                signatures.append(
                    makeSignature(
                        category: .compilation,
                        title: "\(taskPath) · Compilation failure",
                        taskPath: taskPath,
                        exceptionClass: safeException,
                        location: singleTask ? sourceLocation : nil
                    )
                )
            } else {
                signatures.append(
                    makeSignature(
                        category: .executionOther,
                        title: "\(taskPath) · Task execution failure",
                        taskPath: taskPath,
                        exceptionClass: safeException,
                        location: singleTask ? sourceLocation : nil
                    )
                )
            }
        }

        // Compilation exception without failed tasks
        if signatures.isEmpty, let safeException, compilationExceptions.contains(safeException) {
            let title = sourceLocation.map { "\($0.relativePath) · Compilation failure" }
                ?? "\(safeException) · Compilation failure"
            return [
                makeSignature(
                    category: .compilation,
                    title: title,
                    exceptionClass: safeException,
                    location: sourceLocation
                )
            ]
        }

        // 7. Fallback
        if signatures.isEmpty {
            let title: String
            if let sourceLocation {
                title = "\(sourceLocation.relativePath) · Unknown failure"
            } else if let safeException {
                title = "\(safeException) · Unknown failure"
            } else {
                title = FailureCategory.unknown.displayName
            }
            return [
                makeSignature(
                    category: .unknown,
                    title: title,
                    exceptionClass: safeException,
                    location: sourceLocation
                )
            ]
        }

        return deduplicate(signatures)
    }

    public static func extractSafeLocation(from line: String, projectRoot: String) -> SourceLocation? {
        guard !line.isEmpty, line.count <= 4096, !projectRoot.isEmpty else { return nil }
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        guard let candidate = parseLocationCandidate(from: trimmed) else { return nil }
        guard let relativePath = validatedRelativePath(rawPath: candidate.path, projectRoot: projectRoot) else {
            return nil
        }

        return SourceLocation(relativePath: relativePath, line: candidate.line, column: candidate.column)
    }

    private struct LocationCandidate {
        let path: String
        let line: Int?
        let column: Int?
    }

    private static let diagnosticPatterns: [(pattern: String, pathGroup: Int, lineGroup: Int?, columnGroup: Int?)] = [
        // Gradle script: Build file '/path/build.gradle.kts' line: 18
        (#"(?:Build file|Script|Settings file|Initialization script)\s+'([^']+)'\s+line:\s*(\d+)"#, 1, 2, nil),
        // Kotlin alternate: e: /path/Main.kt: (42, 10): ...
        (#"(?:[ewv]:\s+)?((?:file://)?/[^:\s()]+):\s*\((\d+),\s*(\d+)\)"#, 1, 2, 3),
        // Kotlin/Java/generic: e: file:///path/Main.kt:42:10 or /path/Main.java:42: error:
        (#"(?:[ewv]:\s+)?((?:file://)?/[^:\s'"]+):(\d+)(?::(\d+))?(?=[:\s]|$)"#, 1, 2, 3),
    ]

    private static func parseLocationCandidate(from line: String) -> LocationCandidate? {
        for spec in diagnosticPatterns {
            guard let regex = try? NSRegularExpression(pattern: spec.pattern, options: [.caseInsensitive]) else {
                continue
            }
            let nsRange = NSRange(line.startIndex..., in: line)
            guard let match = regex.firstMatch(in: line, range: nsRange),
                  let pathRange = Range(match.range(at: spec.pathGroup), in: line) else {
                continue
            }
            let rawPath = String(line[pathRange])
            let lineNumber: Int? = spec.lineGroup.flatMap { group in
                guard group < match.numberOfRanges,
                      let range = Range(match.range(at: group), in: line) else { return nil }
                return Int(line[range])
            }
            let columnNumber: Int? = spec.columnGroup.flatMap { group in
                guard group < match.numberOfRanges,
                      let range = Range(match.range(at: group), in: line) else { return nil }
                return Int(line[range])
            }
            return LocationCandidate(path: rawPath, line: lineNumber, column: columnNumber)
        }
        return nil
    }

    private static func validatedRelativePath(rawPath: String, projectRoot: String) -> String? {
        let filesystemPath: String
        if rawPath.lowercased().hasPrefix("file://") {
            guard let url = URL(string: rawPath),
                  url.isFileURL,
                  url.query == nil,
                  url.fragment == nil,
                  url.host == nil || url.host?.isEmpty == true || url.host == "localhost" else {
                return nil
            }
            filesystemPath = url.path
        } else {
            filesystemPath = rawPath
        }

        // Reject traversal, relative, home-relative, backslash, and control chars before any normalization.
        guard filesystemPath.hasPrefix("/"),
              !filesystemPath.contains("\\"),
              filesystemPath.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F }) else {
            return nil
        }
        let rawSegments = filesystemPath.split(separator: "/", omittingEmptySubsequences: false)
        if rawSegments.contains("..") || rawSegments.contains(".") {
            return nil
        }

        let normalizedRoot = canonicalPath(projectRoot)
        guard !normalizedRoot.isEmpty, normalizedRoot != "/" else { return nil }
        let normalizedCandidate = canonicalPath(filesystemPath)

        let prefix = normalizedRoot + "/"
        guard normalizedCandidate.hasPrefix(prefix) else { return nil }
        let relative = String(normalizedCandidate.dropFirst(prefix.count))
        guard SourceLocation.isSafeRelativePath(relative),
              !isSensitiveRelativePath(relative) else {
            return nil
        }
        return relative
    }

    private static func canonicalPath(_ path: String) -> String {
        let url = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
        var resolved = url.path
        while resolved.count > 1 && resolved.hasSuffix("/") {
            resolved.removeLast()
        }
        return resolved
    }

    private static func isSensitiveRelativePath(_ relativePath: String) -> Bool {
        for part in relativePath.split(separator: "/") {
            let segment = String(part)
            let lower = segment.lowercased()
            if lower == ".env" || lower.hasPrefix(".env.") { return true }
            if sensitiveExactFilenames.contains(lower) { return true }
            if let dot = lower.lastIndex(of: ".") {
                let ext = String(lower[lower.index(after: dot)...])
                if sensitiveExtensions.contains(ext) { return true }
            }
            if sensitiveSubstrings.contains(where: { lower.contains($0) }) {
                return true
            }
        }
        return false
    }

    private static func makeSignature(
        category: FailureCategory,
        title: String,
        taskPath: String? = nil,
        testCaseKey: String? = nil,
        exceptionClass: String? = nil,
        location: SourceLocation? = nil
    ) -> FailureSignature {
        var keyParts: [String] = [category.rawValue]
        if let testCaseKey {
            keyParts.append("test:\(testCaseKey)")
        } else {
            if let taskPath {
                keyParts.append("task:\(taskPath)")
            }
            if let exceptionClass {
                keyParts.append("exc:\(exceptionClass)")
            }
            if let location {
                keyParts.append("loc:\(location.relativePath)")
            }
        }
        return FailureSignature(
            category: category,
            fingerprint: keyParts.joined(separator: "|"),
            title: title,
            taskPath: taskPath,
            testCaseKey: testCaseKey,
            exceptionClass: exceptionClass,
            location: location
        )
    }

    private static func uniqueFailedTasks(from detail: BuildDetail) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for raw in detail.record.context.failedTasks {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
            result.append(trimmed)
        }
        if result.isEmpty, let reportTasks = detail.report?.tasks {
            for task in reportTasks where task.result == .failed {
                let trimmed = task.path.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
                result.append(trimmed)
            }
        }
        return result
    }

    private static func finalFailingTests(in executions: [TestAttemptRecord]?) -> [TestAttemptRecord] {
        guard let executions, !executions.isEmpty else { return [] }
        return TestCaseSummary.summarize(executions).compactMap { summary in
            guard summary.finalOutcome == .failed else { return nil }
            return summary.attempts.last(where: { $0.outcome == .failed }) ?? summary.attempts.last
        }
        .sorted { $0.caseKey < $1.caseKey }
    }

    private static func taskLeafName(_ taskPath: String) -> String {
        if let colon = taskPath.lastIndex(of: ":") {
            return String(taskPath[taskPath.index(after: colon)...])
        }
        return taskPath
    }

    private static func shortClassName(_ className: String) -> String {
        className.split(separator: ".").last.map(String.init) ?? className
    }

    private static func deduplicate(_ signatures: [FailureSignature]) -> [FailureSignature] {
        var seen: Set<String> = []
        return signatures.filter { seen.insert($0.fingerprint).inserted }
    }
}

public enum FailureGrouper: Sendable {
    public static func group(
        details: [BuildDetail],
        locationsByRunID: [UUID: SourceLocation] = [:]
    ) -> [FailureGroup] {
        let allRecords = details.map(\.record)
        var buckets: [String: [(record: BuildRecord, signature: FailureSignature)]] = [:]

        for detail in details {
            let signatures = FailureClassifier.classify(
                detail: detail,
                sourceLocation: locationsByRunID[detail.record.id]
            )
            var seenInRun: Set<String> = []
            for signature in signatures where seenInRun.insert(signature.fingerprint).inserted {
                buckets[signature.fingerprint, default: []].append((detail.record, signature))
            }
        }

        return buckets.compactMap { _, entries -> FailureGroup? in
            let sorted = entries.sorted { lhs, rhs in
                if lhs.record.startedAt != rhs.record.startedAt {
                    return lhs.record.startedAt > rhs.record.startedAt
                }
                return lhs.record.id.uuidString > rhs.record.id.uuidString
            }
            guard let newest = sorted.first, let oldest = sorted.last else { return nil }
            let lastSuccess = newest.record.previous(in: allRecords)
            let note = comparisonNote(for: newest.record, lastMatchingSuccess: lastSuccess)
            return FailureGroup(
                signature: newest.signature,
                occurrenceCount: sorted.count,
                firstSeen: oldest.record.startedAt,
                lastSeen: newest.record.startedAt,
                firstSeenRunID: oldest.record.id,
                latestRunID: newest.record.id,
                runIDs: sorted.map(\.record.id),
                lastMatchingSuccess: lastSuccess,
                comparisonNote: note
            )
        }
        .sorted { lhs, rhs in
            if lhs.lastSeen != rhs.lastSeen {
                return lhs.lastSeen > rhs.lastSeen
            }
            if lhs.occurrenceCount != rhs.occurrenceCount {
                return lhs.occurrenceCount > rhs.occurrenceCount
            }
            return lhs.signature.fingerprint < rhs.signature.fingerprint
        }
    }

    private static func comparisonNote(for latest: BuildRecord, lastMatchingSuccess: BuildRecord?) -> String {
        if let lastSuccess = lastMatchingSuccess {
            let elapsed = max(0, latest.startedAt.timeIntervalSince(lastSuccess.startedAt))
            return "Last matching success was \(formatElapsed(elapsed)) earlier (same command and recorded settings)."
        }
        if latest.context.partial || latest.context.flags.contains("options omitted") {
            return "Matching success unavailable because this run has incomplete recorded settings."
        }
        return "No earlier matching success in local history."
    }

    private static func formatElapsed(_ interval: TimeInterval) -> String {
        let seconds = Int(interval.rounded())
        if seconds < 60 {
            return seconds == 1 ? "1 second" : "\(seconds) seconds"
        }
        let minutes = Int((interval / 60).rounded())
        if minutes < 60 {
            return minutes == 1 ? "1 minute" : "\(minutes) minutes"
        }
        let hours = Int((interval / 3600).rounded())
        if hours < 48 {
            return hours == 1 ? "1 hour" : "\(hours) hours"
        }
        let days = Int((interval / 86_400).rounded())
        return days == 1 ? "1 day" : "\(days) days"
    }
}
