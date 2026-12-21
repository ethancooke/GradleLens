import Foundation

public enum CacheLocation: String, Codable, Hashable, Sendable, CaseIterable {
    case local
    case remote
    case unknown

    public var displayName: String {
        switch self {
        case .local: "Local"
        case .remote: "Remote"
        case .unknown: "Unknown"
        }
    }
}

public enum CacheOperationKind: String, Codable, Hashable, Sendable, CaseIterable {
    case load
    case store

    public var displayName: String {
        switch self {
        case .load: "Load"
        case .store: "Store"
        }
    }
}

public enum CacheOperationOutcome: String, Codable, Hashable, Sendable, CaseIterable {
    case hit
    case miss
    case stored
    case notStored
    case failed
    case unknown

    public var displayName: String {
        switch self {
        case .hit: "Hit"
        case .miss: "Miss"
        case .stored: "Stored"
        case .notStored: "Not stored"
        case .failed: "Failed"
        case .unknown: "Unknown"
        }
    }
}

public enum CacheOperationValidation: Sendable {
    public static let allowedErrorCategories: Set<String> = [
        "timeout",
        "connection_refused",
        "connection_reset",
        "unauthorized",
        "forbidden",
        "not_found",
        "server_error",
        "corrupt_archive",
        "storage_full",
        "io_error",
        "cancelled",
        "unknown",
    ]

    public static func isValidCacheKey(_ value: String) -> Bool {
        guard value.count >= 8 && value.count <= 128 else { return false }
        return value.range(of: #"^[A-Za-z0-9_-]{8,128}\z"#, options: .regularExpression) != nil
    }

    public static func isValidErrorCategory(_ value: String) -> Bool {
        allowedErrorCategories.contains(value)
    }
}

public struct CacheOperation: Codable, Hashable, Sendable {
    public let taskPath: String
    public let kind: CacheOperationKind
    public let location: CacheLocation
    public let outcome: CacheOperationOutcome
    public let cacheKey: String?
    public let duration: TimeInterval?
    public let archiveSizeBytes: Int64?
    public let errorCategory: String?

    public init(
        taskPath: String,
        kind: CacheOperationKind,
        location: CacheLocation,
        outcome: CacheOperationOutcome,
        cacheKey: String? = nil,
        duration: TimeInterval? = nil,
        archiveSizeBytes: Int64? = nil,
        errorCategory: String? = nil
    ) {
        self.taskPath = taskPath
        self.kind = kind
        self.location = location
        self.outcome = outcome
        self.cacheKey = cacheKey
        self.duration = duration
        self.archiveSizeBytes = archiveSizeBytes
        self.errorCategory = errorCategory
    }

    public var truncatedCacheKey: String? {
        guard let cacheKey else { return nil }
        if cacheKey.count <= 12 { return cacheKey }
        return String(cacheKey.prefix(12))
    }
}

public struct CacheOperationsReport: Codable, Hashable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let runID: UUID?
    public let operations: [CacheOperation]
    public let coverage: EvidenceState

    public init(
        schemaVersion: Int = currentSchemaVersion,
        runID: UUID? = nil,
        operations: [CacheOperation],
        coverage: EvidenceState
    ) {
        self.schemaVersion = schemaVersion
        self.runID = runID
        self.operations = operations
        self.coverage = coverage
    }
}

public enum CacheOperationsParser: Sendable {
    public static func parse(_ data: Data) throws -> CacheOperationsReport {
        let report: CacheOperationsReport
        do {
            report = try JSONDecoder().decode(CacheOperationsReport.self, from: data)
        } catch {
            throw GradleLensError.io("Invalid cache operations JSON: \(error.localizedDescription)")
        }
        try validate(report)
        return report
    }

    public static func validate(_ report: CacheOperationsReport) throws {
        guard report.schemaVersion == CacheOperationsReport.currentSchemaVersion else {
            throw GradleLensError.io(
                "Unsupported cache operations schema version \(report.schemaVersion); expected \(CacheOperationsReport.currentSchemaVersion)."
            )
        }

        if (report.coverage == .empty || report.coverage == .missing || report.coverage == .disabled),
           !report.operations.isEmpty {
            throw GradleLensError.io(
                "Cache operations report declares coverage '\(report.coverage.rawValue)' but contains \(report.operations.count) operations."
            )
        }

        for (index, operation) in report.operations.enumerated() {
            let trimmedTask = operation.taskPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedTask.isEmpty else {
                throw GradleLensError.io("Cache operation \(index) has an empty taskPath.")
            }

            if let key = operation.cacheKey {
                guard CacheOperationValidation.isValidCacheKey(key) else {
                    throw GradleLensError.io(
                        "Cache operation \(index) (\(operation.taskPath)) has an invalid cacheKey token."
                    )
                }
            }

            if let duration = operation.duration {
                guard duration.isFinite && duration >= 0 else {
                    throw GradleLensError.io(
                        "Cache operation \(index) (\(operation.taskPath)) has a negative or non-finite duration."
                    )
                }
            }

            if let size = operation.archiveSizeBytes {
                guard size >= 0 else {
                    throw GradleLensError.io(
                        "Cache operation \(index) (\(operation.taskPath)) has a negative archiveSizeBytes."
                    )
                }
            }

            if let errorCategory = operation.errorCategory {
                guard CacheOperationValidation.isValidErrorCategory(errorCategory) else {
                    throw GradleLensError.io(
                        "Cache operation \(index) (\(operation.taskPath)) has a disallowed errorCategory."
                    )
                }
            }
        }
    }
}

public enum CacheKeyChange: Hashable, Sendable {
    case changed(taskPath: String, previousKey: String, currentKey: String)
    case unchanged(taskPath: String, key: String)
    case unobserved(taskPath: String, previousKey: String?, currentKey: String?)

    public var taskPath: String {
        switch self {
        case .changed(let path, _, _),
             .unchanged(let path, _),
             .unobserved(let path, _, _):
            path
        }
    }

    public static func compare(taskPath: String, previous: String?, current: String?) -> CacheKeyChange {
        guard let previous, let current else {
            return .unobserved(taskPath: taskPath, previousKey: previous, currentKey: current)
        }
        if previous == current {
            return .unchanged(taskPath: taskPath, key: current)
        }
        return .changed(taskPath: taskPath, previousKey: previous, currentKey: current)
    }

    public static func compare(
        previous: CacheOperationsReport,
        current: CacheOperationsReport
    ) -> [CacheKeyChange] {
        let previousKeys = observedKeyByTask(in: previous.operations)
        let currentKeys = observedKeyByTask(in: current.operations)
        let allTasks = Set(previousKeys.keys).union(currentKeys.keys).sorted()
        return allTasks.map { task in
            compare(
                taskPath: task,
                previous: previousKeys[task] ?? nil,
                current: currentKeys[task] ?? nil
            )
        }
    }

    private static func observedKeyByTask(in operations: [CacheOperation]) -> [String: String?] {
        var result: [String: String?] = [:]
        var ambiguous: Set<String> = []
        for op in operations {
            guard !ambiguous.contains(op.taskPath) else { continue }
            guard let key = op.cacheKey, CacheOperationValidation.isValidCacheKey(key) else {
                if result[op.taskPath] == nil {
                    result[op.taskPath] = .some(nil)
                }
                continue
            }
            if let existing = result[op.taskPath], let existingKey = existing, existingKey != key {
                result[op.taskPath] = .some(nil)
                ambiguous.insert(op.taskPath)
            } else {
                result[op.taskPath] = key
            }
        }
        return result
    }
}

public struct CacheOriginSourceRun: Codable, Hashable, Sendable {
    public let runID: UUID
    public let projectPath: String
    public let startedAt: Date
    public let report: CacheOperationsReport

    public init(runID: UUID, projectPath: String, startedAt: Date, report: CacheOperationsReport) {
        self.runID = runID
        self.projectPath = projectPath
        self.startedAt = startedAt
        self.report = report
    }
}

public enum CacheOriginUnverifiedReason: String, Codable, Hashable, Sendable {
    case missingCacheKey = "Cache key was not observed"
    case invalidCacheKey = "Cache key token is invalid"
    case notAHit = "Operation is not a cache hit"
    case noMatchingLocalStore = "No earlier run in local history stored this exact cache key"
    case remoteProducerUnavailable = "Remote cache hit has no matching store in local history"
}

public enum CacheOriginLink: Codable, Hashable, Sendable {
    case verified(producerRunID: UUID, producedAt: Date, cacheKey: String, location: CacheLocation)
    case unverified(reason: CacheOriginUnverifiedReason)

    public var isVerified: Bool {
        if case .verified = self { return true }
        return false
    }
}

public enum CacheOriginResolver: Sendable {
    /// Resolves a hit strictly by matching project, taskPath, exact cacheKey, and an earlier verified store.
    /// Never infers origin from task path alone or timestamp proximity.
    public static func resolve(
        for operation: CacheOperation,
        targetProjectPath: String,
        targetStartedAt: Date,
        history: [CacheOriginSourceRun]
    ) -> CacheOriginLink {
        guard operation.kind == .load && operation.outcome == .hit else {
            return .unverified(reason: .notAHit)
        }
        guard let cacheKey = operation.cacheKey else {
            return .unverified(reason: .missingCacheKey)
        }
        guard CacheOperationValidation.isValidCacheKey(cacheKey) else {
            return .unverified(reason: .invalidCacheKey)
        }

        let eligibleRuns = history
            .filter { $0.projectPath == targetProjectPath && $0.startedAt < targetStartedAt }
            .sorted {
                if $0.startedAt != $1.startedAt {
                    return $0.startedAt > $1.startedAt
                }
                return $0.runID.uuidString > $1.runID.uuidString
            }

        for run in eligibleRuns {
            if let matchingStore = run.report.operations.first(where: { candidate in
                candidate.taskPath == operation.taskPath
                    && candidate.kind == .store
                    && candidate.outcome == .stored
                    && candidate.cacheKey == cacheKey
                    && (operation.location == .unknown || candidate.location == operation.location)
            }) {
                return .verified(
                    producerRunID: run.runID,
                    producedAt: run.startedAt,
                    cacheKey: cacheKey,
                    location: matchingStore.location
                )
            }
        }

        if operation.location == .remote {
            return .unverified(reason: .remoteProducerUnavailable)
        }
        return .unverified(reason: .noMatchingLocalStore)
    }
}

public struct CacheOperationsSummary: Hashable, Sendable {
    public let localLoads: Int
    public let localHits: Int
    public let localMisses: Int
    public let localStores: Int
    public let localFailures: Int
    public let remoteLoads: Int
    public let remoteHits: Int
    public let remoteMisses: Int
    public let remoteStores: Int
    public let remoteFailures: Int
    public let unknownLocationOperations: Int
    public let totalLoadDuration: TimeInterval?
    public let totalStoreDuration: TimeInterval?
    public let totalArchiveBytesLoaded: Int64?
    public let totalArchiveBytesStored: Int64?
    public let observedHitRate: Double?

    public var totalLoads: Int { localLoads + remoteLoads }
    public var totalHits: Int { localHits + remoteHits }
    public var totalMisses: Int { localMisses + remoteMisses }
    public var totalStores: Int { localStores + remoteStores }
    public var totalFailures: Int { localFailures + remoteFailures }

    public init(report: CacheOperationsReport) {
        var localLoads = 0, localHits = 0, localMisses = 0, localStores = 0, localFailures = 0
        var remoteLoads = 0, remoteHits = 0, remoteMisses = 0, remoteStores = 0, remoteFailures = 0
        var unknownLocation = 0
        var loadDurationSum: TimeInterval = 0
        var hasLoadDuration = false
        var storeDurationSum: TimeInterval = 0
        var hasStoreDuration = false
        var loadedBytesSum: Int64 = 0
        var hasLoadedBytes = false
        var storedBytesSum: Int64 = 0
        var hasStoredBytes = false
        var allHits = 0
        var allMisses = 0

        for op in report.operations {
            switch op.location {
            case .local:
                switch op.kind {
                case .load:
                    localLoads += 1
                    if op.outcome == .hit { localHits += 1 }
                    if op.outcome == .miss { localMisses += 1 }
                case .store:
                    if op.outcome == .stored { localStores += 1 }
                }
                if op.outcome == .failed { localFailures += 1 }
            case .remote:
                switch op.kind {
                case .load:
                    remoteLoads += 1
                    if op.outcome == .hit { remoteHits += 1 }
                    if op.outcome == .miss { remoteMisses += 1 }
                case .store:
                    if op.outcome == .stored { remoteStores += 1 }
                }
                if op.outcome == .failed { remoteFailures += 1 }
            case .unknown:
                unknownLocation += 1
            }

            if op.kind == .load {
                if op.outcome == .hit { allHits += 1 }
                if op.outcome == .miss { allMisses += 1 }
                if let duration = op.duration {
                    loadDurationSum += duration
                    hasLoadDuration = true
                }
                if op.outcome == .hit, let bytes = op.archiveSizeBytes {
                    loadedBytesSum += bytes
                    hasLoadedBytes = true
                }
            } else if op.kind == .store {
                if let duration = op.duration {
                    storeDurationSum += duration
                    hasStoreDuration = true
                }
                if op.outcome == .stored, let bytes = op.archiveSizeBytes {
                    storedBytesSum += bytes
                    hasStoredBytes = true
                }
            }
        }

        self.localLoads = localLoads
        self.localHits = localHits
        self.localMisses = localMisses
        self.localStores = localStores
        self.localFailures = localFailures
        self.remoteLoads = remoteLoads
        self.remoteHits = remoteHits
        self.remoteMisses = remoteMisses
        self.remoteStores = remoteStores
        self.remoteFailures = remoteFailures
        self.unknownLocationOperations = unknownLocation
        self.totalLoadDuration = hasLoadDuration ? loadDurationSum : nil
        self.totalStoreDuration = hasStoreDuration ? storeDurationSum : nil
        self.totalArchiveBytesLoaded = hasLoadedBytes ? loadedBytesSum : nil
        self.totalArchiveBytesStored = hasStoredBytes ? storedBytesSum : nil

        let denominator = allHits + allMisses
        self.observedHitRate = denominator > 0 ? Double(allHits) / Double(denominator) : nil
    }
}
