import Foundation

public enum CacheEligibility: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    case cacheable
    case disabled
    case ineligible
    case unknown

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .cacheable: "Cacheable"
        case .disabled: "Cache disabled"
        case .ineligible: "Ineligible"
        case .unknown: "Unknown"
        }
    }

    public static let allowedReasons: Set<String> = [
        "Restored from build cache",
        "Build cache disabled for this build",
        "Caching not enabled for task",
        "Caching disabled for task",
        "No declared outputs",
        "Overlapping outputs",
        "Task not cacheable",
        "Unknown task implementation",
        "Unconfirmed with configuration cache",
        "Cache eligibility not exposed by task event",
    ]

    public static func sanitizedReason(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed.count <= 96,
              allowedReasons.contains(trimmed) else {
            return nil
        }
        return trimmed
    }
}

public struct CacheEligibilitySummary: Sendable, Hashable {
    public let total: Int
    public let cacheable: Int
    public let disabled: Int
    public let ineligible: Int
    public let unknown: Int
    public let fromCache: Int
    public let upToDate: Int
    public let executed: Int

    public init(tasks: [ProfileTask]) {
        var cacheable = 0
        var disabled = 0
        var ineligible = 0
        var unknown = 0
        var fromCache = 0
        var upToDate = 0
        var executed = 0

        for task in tasks {
            let effective: CacheEligibility = task.result == .fromCache
                ? .cacheable
                : (task.cacheEligibility ?? .unknown)
            switch effective {
            case .cacheable: cacheable += 1
            case .disabled: disabled += 1
            case .ineligible: ineligible += 1
            case .unknown: unknown += 1
            }

            switch task.result {
            case .fromCache: fromCache += 1
            case .upToDate: upToDate += 1
            case .executed: executed += 1
            default: break
            }
        }

        self.total = tasks.count
        self.cacheable = cacheable
        self.disabled = disabled
        self.ineligible = ineligible
        self.unknown = unknown
        self.fromCache = fromCache
        self.upToDate = upToDate
        self.executed = executed
    }

    public var observedCacheHits: Int { fromCache }

    public var provenCacheMisses: Int { 0 }

    public var hasObservedEligibility: Bool {
        cacheable > 0 || disabled > 0 || ineligible > 0
    }
}
