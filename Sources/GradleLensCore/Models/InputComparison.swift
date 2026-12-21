import CryptoKit
import Darwin
import Foundation

public struct InputFingerprint: Hashable, Codable, Sendable {
    public enum Category: String, Hashable, Codable, Sendable {
        case buildScript = "Build script"
        case inputFile = "Input file"
    }

    public static let maxByteCount = 262_144

    public let path: String
    public let sha256: String
    public let byteCount: Int
    public let category: Category

    public init(path: String, sha256: String, byteCount: Int, category: Category = .inputFile) {
        self.path = path
        self.sha256 = sha256
        self.byteCount = byteCount
        self.category = category
    }

    public init?(validatedPath path: String, sha256: String, byteCount: Int, category: Category = .inputFile) {
        let candidate = Self(path: path, sha256: sha256, byteCount: byteCount, category: category)
        guard candidate.valid else { return nil }
        self = candidate
    }

    public var valid: Bool {
        Self.isSafeRelativePath(path)
            && Data(base64Encoded: sha256)?.count == 32
            && (0...Self.maxByteCount).contains(byteCount)
    }

    public static func isSafeRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty,
              path.count <= 512,
              !path.hasPrefix("/"),
              !path.hasSuffix("/"),
              !path.contains("\\"),
              !path.contains("\0"),
              path.range(of: #"[\x00-\x1F\x7F]"#, options: .regularExpression) == nil
        else { return false }

        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard (1...12).contains(parts.count) else { return false }

        for part in parts {
            let segment = String(part)
            guard !segment.isEmpty,
                  segment.count <= 120,
                  segment != ".",
                  segment != "..",
                  segment.range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil
            else { return false }

            let lower = segment.lowercased()
            if lower == ".env" || lower.hasPrefix(".env.") { return false }
            if lower.hasSuffix(".keystore") || lower.hasSuffix(".jks") || lower.hasSuffix(".pem") || lower.hasSuffix(".p12") {
                return false
            }
            if segment.range(
                of: "password|passwd|credential|token|secret|signing|private|key|authorization|auth|cookie|bearer",
                options: [.caseInsensitive, .regularExpression]
            ) != nil {
                return false
            }
        }
        return true
    }

    public static func shortDigest(_ base64SHA256: String?) -> String? {
        guard let base64SHA256, let raw = Data(base64Encoded: base64SHA256), raw.count == 32 else { return nil }
        return raw.prefix(6).map { String(format: "%02x", $0) }.joined()
    }
}

public enum InputFingerprinter {
    public static func fingerprint(
        file relativePath: String,
        in projectRoot: String,
        category: InputFingerprint.Category = .inputFile
    ) throws -> InputFingerprint {
        guard InputFingerprint.isSafeRelativePath(relativePath) else {
            throw GradleLensError.io("Refused unsafe or sensitive input path: \(relativePath)")
        }

        let rootURL = URL(filePath: projectRoot, directoryHint: .isDirectory).resolvingSymlinksInPath()
        let rootPath = rootURL.path

        var currentURL = rootURL
        for component in relativePath.split(separator: "/") {
            currentURL = currentURL.appendingPathComponent(String(component))
            var info = stat()
            guard lstat(currentURL.path, &info) == 0 else {
                throw GradleLensError.io("Input file is unavailable: \(relativePath)")
            }
            if (info.st_mode & S_IFMT) == S_IFLNK {
                throw GradleLensError.io("Refused symlinked input path: \(relativePath)")
            }
        }

        let expectedPath = rootURL.appendingPathComponent(relativePath).path
        guard currentURL.resolvingSymlinksInPath().path == expectedPath,
              expectedPath.hasPrefix(rootPath.hasSuffix("/") ? rootPath : rootPath + "/")
        else {
            throw GradleLensError.io("Refused path escaping project root: \(relativePath)")
        }

        // O_NOFOLLOW prevents following a symlink swapped in after lstat.
        let fd = open(expectedPath, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else {
            throw GradleLensError.io("Could not safely open input file: \(relativePath)")
        }
        defer { close(fd) }

        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            throw GradleLensError.io("Input path is not a regular file: \(relativePath)")
        }
        guard info.st_size >= 0 && info.st_size <= InputFingerprint.maxByteCount else {
            throw GradleLensError.io("Input file exceeds the \(InputFingerprint.maxByteCount) byte fingerprint limit: \(relativePath)")
        }

        var hasher = SHA256()
        var total = 0
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            let count = buffer.withUnsafeMutableBytes { raw in
                Darwin.read(fd, raw.baseAddress, raw.count)
            }
            if count > 0 {
                total += count
                if total > InputFingerprint.maxByteCount {
                    throw GradleLensError.io("Input file exceeds the \(InputFingerprint.maxByteCount) byte fingerprint limit: \(relativePath)")
                }
                buffer.withUnsafeBytes { raw in
                    hasher.update(bufferPointer: UnsafeRawBufferPointer(start: raw.baseAddress, count: count))
                }
            } else if count == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                throw GradleLensError.io("Failed while reading input file: \(relativePath)")
            }
        }

        let digest = Data(hasher.finalize()).base64EncodedString()
        guard let fingerprint = InputFingerprint(validatedPath: relativePath, sha256: digest, byteCount: total, category: category) else {
            throw GradleLensError.io("Generated fingerprint failed validation for: \(relativePath)")
        }
        return fingerprint
    }

    public static func fingerprint(
        files relativePaths: [String],
        in projectRoot: String,
        category: InputFingerprint.Category = .inputFile
    ) throws -> [InputFingerprint] {
        let uniqueSorted = Array(Set(relativePaths)).sorted()
        return try uniqueSorted.map { path in
            try fingerprint(file: path, in: projectRoot, category: category)
        }
    }
}

public struct PropertyDiff: Hashable, Sendable, Identifiable {
    public enum Status: String, Hashable, Sendable {
        case added = "Added"
        case removed = "Removed"
        case presentInBoth = "Present in both"
        case unavailable = "Unavailable"
    }

    public var id: String { name }
    public let name: String
    public let status: Status
    public let inBaseline: Bool?
    public let inCandidate: Bool?
    public let baselineScript: BuildTrace.Script?
    public let candidateScript: BuildTrace.Script?
    public let line: Int?

    public init(
        name: String,
        status: Status,
        inBaseline: Bool?,
        inCandidate: Bool?,
        baselineScript: BuildTrace.Script? = nil,
        candidateScript: BuildTrace.Script? = nil,
        line: Int? = nil
    ) {
        self.name = name
        self.status = status
        self.inBaseline = inBaseline
        self.inCandidate = inCandidate
        self.baselineScript = baselineScript
        self.candidateScript = candidateScript
        self.line = line
    }

    public var displayName: String {
        name.hasPrefix("-P") ? name : "-P\(name)"
    }
}

public struct FileFingerprintDiff: Hashable, Sendable, Identifiable {
    public enum Status: String, Hashable, Sendable {
        case changed = "Changed"
        case added = "Added"
        case removed = "Removed"
        case unchanged = "Unchanged"
    }

    public var id: String { "\(category.rawValue):\(path)" }
    public let path: String
    public let category: InputFingerprint.Category
    public let status: Status
    public let baselineSHA256: String?
    public let candidateSHA256: String?
    public let baselineByteCount: Int?
    public let candidateByteCount: Int?

    public init(
        path: String,
        category: InputFingerprint.Category,
        status: Status,
        baselineSHA256: String?,
        candidateSHA256: String?,
        baselineByteCount: Int? = nil,
        candidateByteCount: Int? = nil
    ) {
        self.path = path
        self.category = category
        self.status = status
        self.baselineSHA256 = baselineSHA256
        self.candidateSHA256 = candidateSHA256
        self.baselineByteCount = baselineByteCount
        self.candidateByteCount = candidateByteCount
    }

    public var baselineShortDigest: String? { InputFingerprint.shortDigest(baselineSHA256) }
    public var candidateShortDigest: String? { InputFingerprint.shortDigest(candidateSHA256) }
}

public enum PairCoverage: String, Hashable, Sendable {
    case observed = "Observed on both runs"
    case missingOnBaseline = "Missing on Run A"
    case missingOnCandidate = "Missing on Run B"
    case missingOnBoth = "Missing on both runs"
}

public struct PairInputChanges: Hashable, Sendable {
    public let coverage: PairCoverage
    public let propertyDiffs: [PropertyDiff]
    public let fileDiffs: [FileFingerprintDiff]
    public let hasFullTraceSnapshots: Bool

    public init(
        coverage: PairCoverage,
        propertyDiffs: [PropertyDiff],
        fileDiffs: [FileFingerprintDiff],
        hasFullTraceSnapshots: Bool = true
    ) {
        self.coverage = coverage
        self.propertyDiffs = propertyDiffs
        self.fileDiffs = fileDiffs
        self.hasFullTraceSnapshots = hasFullTraceSnapshots
    }

    public var changedProperties: [PropertyDiff] {
        propertyDiffs.filter { $0.status == .added || $0.status == .removed }
    }

    public var unchangedProperties: [PropertyDiff] {
        propertyDiffs.filter { $0.status == .presentInBoth }
    }

    public var changedFiles: [FileFingerprintDiff] {
        fileDiffs.filter { $0.status != .unchanged }
    }

    public var unchangedFiles: [FileFingerprintDiff] {
        fileDiffs.filter { $0.status == .unchanged }
    }

    public var hasObservedDifference: Bool {
        !changedProperties.isEmpty || !changedFiles.isEmpty
    }

    public var coverageMessage: String? {
        switch coverage {
        case .observed:
            nil
        case .missingOnBaseline:
            "Trace data is missing on Run A. Enable tracing in Capture a run for both builds to compare controlled properties and build scripts without false additions."
        case .missingOnCandidate:
            "Trace data is missing on Run B. Enable tracing in Capture a run for both builds to compare controlled properties and build scripts without false removals."
        case .missingOnBoth:
            "Trace data is missing on both runs. Enable tracing in Capture a run for both builds to compare controlled properties and build scripts."
        }
    }
}

public struct GradleExecutionHistoryEntry: Hashable, Sendable, Identifiable {
    public var id: String { path }
    public let path: String
    public let outcome: TaskResult
    public let previousOutcomeInPair: TaskResult?
    public let reasons: [String]
    public let changedInputs: [String]

    public init(
        path: String,
        outcome: TaskResult,
        previousOutcomeInPair: TaskResult? = nil,
        reasons: [String],
        changedInputs: [String]
    ) {
        self.path = path
        self.outcome = outcome
        self.previousOutcomeInPair = previousOutcomeInPair
        self.reasons = reasons
        self.changedInputs = changedInputs
    }
}

public struct GradleExecutionHistory: Hashable, Sendable {
    public let candidateRunID: UUID
    public let hasInputMetadata: Bool
    public let entries: [GradleExecutionHistoryEntry]
    public let isAdjacentPair: Bool?
    public let intermediateRunCount: Int?
    public let scopeNote: String

    public init(
        candidateRunID: UUID,
        hasInputMetadata: Bool,
        entries: [GradleExecutionHistoryEntry],
        isAdjacentPair: Bool?,
        intermediateRunCount: Int?,
        scopeNote: String
    ) {
        self.candidateRunID = candidateRunID
        self.hasInputMetadata = hasInputMetadata
        self.entries = entries
        self.isAdjacentPair = isAdjacentPair
        self.intermediateRunCount = intermediateRunCount
        self.scopeNote = scopeNote
    }

    public var reportedInputNames: [String] {
        Array(Set(entries.flatMap(\.changedInputs))).sorted()
    }

    public var hasReportedChanges: Bool {
        !entries.isEmpty
    }
}

public struct InputComparison: Hashable, Sendable {
    public static let baseHistoryScopeNote =
        "Gradle's changed-input reasons compare Run B against the previous execution on disk, not necessarily Run A."

    public let baselineID: UUID
    public let candidateID: UUID
    public let baselineTimestamp: Date
    public let candidateTimestamp: Date
    public let isReversedOrder: Bool
    public let pairChanges: PairInputChanges
    public let gradleExecutionHistory: GradleExecutionHistory
    public let isAdjacentPair: Bool?
    public let historyScopeNote: String

    public init(
        baselineID: UUID,
        candidateID: UUID,
        baselineTimestamp: Date,
        candidateTimestamp: Date,
        pairChanges: PairInputChanges,
        gradleExecutionHistory: GradleExecutionHistory
    ) {
        self.baselineID = baselineID
        self.candidateID = candidateID
        self.baselineTimestamp = baselineTimestamp
        self.candidateTimestamp = candidateTimestamp
        self.isReversedOrder = candidateTimestamp < baselineTimestamp
        self.pairChanges = pairChanges
        self.gradleExecutionHistory = gradleExecutionHistory
        self.isAdjacentPair = gradleExecutionHistory.isAdjacentPair
        self.historyScopeNote = gradleExecutionHistory.scopeNote
    }

    public static func compare(
        baseline: BuildDetail,
        candidate: BuildDetail,
        baselineFingerprints: [InputFingerprint] = [],
        candidateFingerprints: [InputFingerprint] = [],
        intermediateRunCount: Int? = nil
    ) -> InputComparison {
        let sameProject = baseline.record.projectID == candidate.record.projectID
        let baseTrace = sameProject ? baseline.report?.trace : nil
        let candTrace = sameProject ? candidate.report?.trace : nil
        let coverage = pairCoverage(hasBaseline: baseTrace != nil, hasCandidate: candTrace != nil)

        var propertyDiffs: [PropertyDiff] = []
        var fileDiffs: [FileFingerprintDiff] = []

        if let baseTrace, let candTrace {
            let baseProps = Set(baseTrace.properties)
            let candProps = Set(candTrace.properties)
            for name in baseProps.union(candProps).sorted() {
                let inA = baseProps.contains(name)
                let inB = candProps.contains(name)
                let status: PropertyDiff.Status = switch (inA, inB) {
                case (false, true): .added
                case (true, false): .removed
                case (true, true): .presentInBoth
                case (false, false): .unavailable
                }
                let (scriptA, lineA) = markerLocation(name, in: baseTrace)
                let (scriptB, lineB) = markerLocation(name, in: candTrace)
                propertyDiffs.append(
                    PropertyDiff(
                        name: name,
                        status: status,
                        inBaseline: inA,
                        inCandidate: inB,
                        baselineScript: scriptA,
                        candidateScript: scriptB,
                        line: lineB ?? lineA
                    )
                )
            }

            let baseScripts = Dictionary(uniqueKeysWithValues: baseTrace.scripts.map { ($0.file, $0) })
            let candScripts = Dictionary(uniqueKeysWithValues: candTrace.scripts.map { ($0.file, $0) })
            for path in Set(baseScripts.keys).union(candScripts.keys).sorted() {
                let left = baseScripts[path]
                let right = candScripts[path]
                let status: FileFingerprintDiff.Status = switch (left, right) {
                case (nil, .some): .added
                case (.some, nil): .removed
                case let (.some(lhs), .some(rhs)): lhs.sha256 == rhs.sha256 ? .unchanged : .changed
                case (nil, nil): .unchanged
                }
                fileDiffs.append(
                    FileFingerprintDiff(
                        path: path,
                        category: .buildScript,
                        status: status,
                        baselineSHA256: left?.sha256,
                        candidateSHA256: right?.sha256
                    )
                )
            }
        }

        let validBaseFiles = Dictionary(
            baselineFingerprints.filter(\.valid).map { ($0.path, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        let validCandFiles = Dictionary(
            candidateFingerprints.filter(\.valid).map { ($0.path, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        if !validBaseFiles.isEmpty || !validCandFiles.isEmpty {
            for path in Set(validBaseFiles.keys).union(validCandFiles.keys).sorted() {
                let left = validBaseFiles[path]
                let right = validCandFiles[path]
                let category = right?.category ?? left?.category ?? .inputFile
                let status: FileFingerprintDiff.Status = switch (left, right) {
                case (nil, .some): .added
                case (.some, nil): .removed
                case let (.some(lhs), .some(rhs)): lhs.sha256 == rhs.sha256 ? .unchanged : .changed
                case (nil, nil): .unchanged
                }
                fileDiffs.append(
                    FileFingerprintDiff(
                        path: path,
                        category: category,
                        status: status,
                        baselineSHA256: left?.sha256,
                        candidateSHA256: right?.sha256,
                        baselineByteCount: left?.byteCount,
                        candidateByteCount: right?.byteCount
                    )
                )
            }
        }

        let pairChanges = PairInputChanges(
            coverage: coverage,
            propertyDiffs: propertyDiffs,
            fileDiffs: fileDiffs,
            hasFullTraceSnapshots: true
        )

        let baselineOutcomes = Dictionary(
            (baseline.report?.tasks ?? []).map { ($0.path, $0.result) },
            uniquingKeysWith: { first, _ in first }
        )
        let candidateTasks = candidate.report?.tasks ?? []
        let hasInputMetadata = candidateTasks.contains { $0.changedInputs != nil }
        let entries = candidateTasks
            .filter { task in
                !(task.changedInputs ?? []).isEmpty
                    || task.reasons.contains { $0.localizedCaseInsensitiveContains("input") }
            }
            .sorted { $0.path < $1.path }
            .map { task in
                GradleExecutionHistoryEntry(
                    path: task.path,
                    outcome: task.result,
                    previousOutcomeInPair: baselineOutcomes[task.path],
                    reasons: task.reasons,
                    changedInputs: task.changedInputs ?? []
                )
            }

        let isReversed = candidate.record.startedAt < baseline.record.startedAt
        let isAdjacent = intermediateRunCount.map { $0 == 0 }
        let scopeNote = makeScopeNote(
            isReversed: isReversed,
            intermediateRunCount: intermediateRunCount,
            hasHistoryChanges: !entries.isEmpty,
            pairObserved: pairChanges.coverage == .observed,
            pairHasDiff: pairChanges.hasObservedDifference
        )

        let history = GradleExecutionHistory(
            candidateRunID: candidate.record.id,
            hasInputMetadata: hasInputMetadata,
            entries: entries,
            isAdjacentPair: isAdjacent,
            intermediateRunCount: intermediateRunCount,
            scopeNote: scopeNote
        )

        return InputComparison(
            baselineID: baseline.record.id,
            candidateID: candidate.record.id,
            baselineTimestamp: baseline.record.startedAt,
            candidateTimestamp: candidate.record.startedAt,
            pairChanges: pairChanges,
            gradleExecutionHistory: history
        )
    }

    /// Projection from `BuildComparison` for views that do not hold raw `BuildDetail` snapshots.
    /// Unchanged properties and unchanged script hashes are not present in `traceFindings`.
    public init(comparison: BuildComparison, intermediateRunCount: Int? = nil) {
        let sameProject = comparison.baseline.projectID == comparison.candidate.projectID
        let hasBaselineTrace = sameProject && comparison.baseline.context.effectiveCoverage.trace.isObserved
        let hasCandidateTrace = sameProject && comparison.candidate.context.effectiveCoverage.trace.isObserved
        let coverage = Self.pairCoverage(hasBaseline: hasBaselineTrace, hasCandidate: hasCandidateTrace)

        var propertyDiffs: [PropertyDiff] = []
        var fileDiffsByPath: [String: FileFingerprintDiff] = [:]

        if coverage == .observed {
            for finding in comparison.traceFindings {
                switch finding.kind {
                case .supplied:
                    let cleanName = finding.name.hasPrefix("-P") ? String(finding.name.dropFirst(2)) : finding.name
                    propertyDiffs.append(
                        PropertyDiff(
                            name: cleanName,
                            status: .added,
                            inBaseline: false,
                            inCandidate: true,
                            candidateScript: finding.script,
                            line: finding.line
                        )
                    )
                case .omitted:
                    let cleanName = finding.name.hasPrefix("-P") ? String(finding.name.dropFirst(2)) : finding.name
                    propertyDiffs.append(
                        PropertyDiff(
                            name: cleanName,
                            status: .removed,
                            inBaseline: true,
                            inCandidate: false,
                            baselineScript: finding.script,
                            line: finding.line
                        )
                    )
                case .script:
                    fileDiffsByPath[finding.name] = FileFingerprintDiff(
                        path: finding.name,
                        category: .buildScript,
                        status: .changed,
                        baselineSHA256: nil,
                        candidateSHA256: nil
                    )
                case .addedRule, .removedRule:
                    if let script = finding.script {
                        fileDiffsByPath[script.file] = FileFingerprintDiff(
                            path: script.file,
                            category: .buildScript,
                            status: .changed,
                            baselineSHA256: nil,
                            candidateSHA256: script.sha256
                        )
                    }
                case .input:
                    break
                }
            }
        }

        let pairChanges = PairInputChanges(
            coverage: coverage,
            propertyDiffs: propertyDiffs.sorted { $0.name < $1.name },
            fileDiffs: fileDiffsByPath.values.sorted { $0.path < $1.path },
            hasFullTraceSnapshots: false
        )

        var entriesByPath: [String: GradleExecutionHistoryEntry] = [:]
        for task in comparison.sharedTaskDeltas {
            let hasInputReason = task.reasons.contains { $0.localizedCaseInsensitiveContains("input") }
            guard !task.changedInputs.isEmpty || hasInputReason else { continue }
            entriesByPath[task.path] = GradleExecutionHistoryEntry(
                path: task.path,
                outcome: task.candidateResult ?? .unknown,
                previousOutcomeInPair: task.baselineResult,
                reasons: task.reasons,
                changedInputs: task.changedInputs
            )
        }
        for finding in comparison.traceFindings where finding.kind == .input {
            for path in finding.tasks where entriesByPath[path] == nil {
                entriesByPath[path] = GradleExecutionHistoryEntry(
                    path: path,
                    outcome: .unknown,
                    previousOutcomeInPair: nil,
                    reasons: [],
                    changedInputs: []
                )
            }
        }

        let entries = entriesByPath.values.sorted { $0.path < $1.path }
        let hasInputMetadata = !entries.isEmpty || comparison.sharedTaskDeltas.contains { !$0.changedInputs.isEmpty || !$0.reasons.isEmpty }
        let isReversed = comparison.candidate.startedAt < comparison.baseline.startedAt
        let isAdjacent = intermediateRunCount.map { $0 == 0 }
        let scopeNote = Self.makeScopeNote(
            isReversed: isReversed,
            intermediateRunCount: intermediateRunCount,
            hasHistoryChanges: !entries.isEmpty,
            pairObserved: pairChanges.coverage == .observed,
            pairHasDiff: pairChanges.hasObservedDifference
        )

        let history = GradleExecutionHistory(
            candidateRunID: comparison.candidate.id,
            hasInputMetadata: hasInputMetadata,
            entries: entries,
            isAdjacentPair: isAdjacent,
            intermediateRunCount: intermediateRunCount,
            scopeNote: scopeNote
        )

        self.init(
            baselineID: comparison.baseline.id,
            candidateID: comparison.candidate.id,
            baselineTimestamp: comparison.baseline.startedAt,
            candidateTimestamp: comparison.candidate.startedAt,
            pairChanges: pairChanges,
            gradleExecutionHistory: history
        )
    }

    private static func pairCoverage(hasBaseline: Bool, hasCandidate: Bool) -> PairCoverage {
        switch (hasBaseline, hasCandidate) {
        case (true, true): .observed
        case (false, true): .missingOnBaseline
        case (true, false): .missingOnCandidate
        case (false, false): .missingOnBoth
        }
    }

    private static func markerLocation(_ key: String, in trace: BuildTrace) -> (BuildTrace.Script?, Int?) {
        for script in trace.scripts {
            if let marker = script.markers.first(where: { !$0.isRule && $0.name == key }) {
                return (script, marker.line)
            }
        }
        return (nil, nil)
    }

    private static func makeScopeNote(
        isReversed: Bool,
        intermediateRunCount: Int?,
        hasHistoryChanges: Bool,
        pairObserved: Bool,
        pairHasDiff: Bool
    ) -> String {
        var sentences: [String] = []
        if isReversed {
            sentences.append("Run B ran earlier than Run A.")
        } else if let intermediateRunCount, intermediateRunCount > 0 {
            let noun = intermediateRunCount == 1 ? "run" : "runs"
            sentences.append("\(intermediateRunCount) other recorded \(noun) occurred between Run A and Run B.")
        }
        sentences.append(baseHistoryScopeNote)
        if hasHistoryChanges && pairObserved && !pairHasDiff {
            sentences.append("Because the selected A/B pair shows no property or file difference, Run B may have reverted a change from an intervening run.")
        }
        return sentences.joined(separator: " ")
    }
}
