import Foundation

public struct RepositoryPrivacyPolicy: Hashable, Codable, Sendable {
    public static let publicRepositoryHosts: Set<String> = [
        "repo.maven.apache.org",
        "repo1.maven.org",
        "dl.google.com",
        "plugins.gradle.org",
        "jcenter.bintray.com",
        "jitpack.io",
        "s01.oss.sonatype.org",
        "oss.sonatype.org",
        "central.sonatype.com",
    ]

    public var allowPublicRepositoryHosts: Bool
    public var allowPrivateRepositoryHosts: Bool

    public init(
        allowPublicRepositoryHosts: Bool = true,
        allowPrivateRepositoryHosts: Bool = false
    ) {
        self.allowPublicRepositoryHosts = allowPublicRepositoryHosts
        self.allowPrivateRepositoryHosts = allowPrivateRepositoryHosts
    }
}

public enum RepositoryAddressSanitizer: Sendable {
    public static let privateLabel = "Private repository"
    public static let redactedPublicLabel = "Repository (redacted)"

    public static func sanitize(
        _ rawURLOrHost: String,
        policy: RepositoryPrivacyPolicy = .init()
    ) -> (label: String, isPrivate: Bool, redactedCredentials: Bool, redactedQuery: Bool) {
        let trimmed = rawURLOrHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return (privateLabel, true, false, false)
        }

        // Preserve opaque private labels without leaking arbitrary text.
        if trimmed == privateLabel {
            return (privateLabel, true, false, false)
        }

        var working = trimmed
        var redactedQuery = false
        var redactedCredentials = false

        if let fragmentIndex = working.firstIndex(of: "#") {
            working = String(working[..<fragmentIndex])
        }

        if let queryIndex = working.firstIndex(of: "?") {
            redactedQuery = true
            working = String(working[..<queryIndex])
        }

        var scheme: String?
        if let schemeRange = working.range(of: "://") {
            scheme = String(working[..<schemeRange.lowerBound]).lowercased()
            working = String(working[schemeRange.upperBound...])
        } else if working.lowercased().hasPrefix("file:") {
            return (privateLabel, true, redactedCredentials, redactedQuery)
        }

        if scheme == "file" {
            return (privateLabel, true, redactedCredentials, redactedQuery)
        }

        // Restrict to authority before any path segment.
        if let slashIndex = working.firstIndex(of: "/") {
            working = String(working[..<slashIndex])
        }

        // Strip userinfo using the last '@' so malformed values with multiple '@' cannot leak.
        if let atIndex = working.lastIndex(of: "@") {
            redactedCredentials = true
            working = String(working[working.index(after: atIndex)...])
        }

        let host = extractNormalizedHost(from: working)
        guard let host, !host.isEmpty else {
            return (privateLabel, true, redactedCredentials, redactedQuery)
        }

        if RepositoryPrivacyPolicy.publicRepositoryHosts.contains(host) {
            if policy.allowPublicRepositoryHosts {
                return (host, false, redactedCredentials, redactedQuery)
            }
            return (redactedPublicLabel, false, redactedCredentials, redactedQuery)
        }

        if policy.allowPrivateRepositoryHosts, isSafeDisplayHost(host) {
            return (host, true, redactedCredentials, redactedQuery)
        }

        return (privateLabel, true, redactedCredentials, redactedQuery)
    }

    private static func extractNormalizedHost(from authority: String) -> String? {
        guard !authority.isEmpty else { return nil }

        if authority.hasPrefix("[") {
            guard let closeIndex = authority.firstIndex(of: "]") else { return nil }
            let inside = authority[authority.index(after: authority.startIndex)..<closeIndex]
            let lowered = inside.lowercased()
            return lowered.isEmpty ? nil : lowered
        }

        let colonCount = authority.filter { $0 == ":" }.count
        let rawHost: String
        if colonCount == 1, let colonIndex = authority.firstIndex(of: ":") {
            let portPart = authority[authority.index(after: colonIndex)...]
            guard portPart.allSatisfy(\.isASCII) && portPart.allSatisfy(\.isNumber) else {
                return nil
            }
            rawHost = String(authority[..<colonIndex])
        } else if colonCount > 1 {
            // Unbracketed IPv6 literal.
            rawHost = authority
        } else {
            rawHost = authority
        }

        var normalized = rawHost.lowercased()
        while normalized.hasSuffix(".") {
            normalized.removeLast()
        }
        guard !normalized.isEmpty else { return nil }
        guard !normalized.contains(where: { $0.isWhitespace || $0.isNewline }) else {
            return nil
        }
        return normalized
    }

    private static func isSafeDisplayHost(_ host: String) -> Bool {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789.-:")
        return host.unicodeScalars.allSatisfy { allowed.contains($0) }
    }
}

public enum RepositoryRequestKind: String, Codable, Hashable, Sendable, CaseIterable {
    case metadata
    case artifact
    case head
    case unknown

    public var displayName: String {
        switch self {
        case .metadata: "Metadata"
        case .artifact: "Artifact"
        case .head: "HEAD"
        case .unknown: "Unknown"
        }
    }
}

public enum RepositoryRequestOutcome: String, Codable, Hashable, Sendable, CaseIterable {
    case succeeded
    case notFound
    case timeout
    case unauthorized
    case connectionFailed
    case serverError
    case offlineUnavailable
    case unknown

    public var displayName: String {
        switch self {
        case .succeeded: "Succeeded"
        case .notFound: "Not found"
        case .timeout: "Timeout"
        case .unauthorized: "Unauthorized"
        case .connectionFailed: "Connection failed"
        case .serverError: "Server error"
        case .offlineUnavailable: "Offline unavailable"
        case .unknown: "Unknown"
        }
    }

    public var isFailure: Bool {
        switch self {
        case .succeeded, .unknown:
            false
        case .notFound, .timeout, .unauthorized, .connectionFailed, .serverError, .offlineUnavailable:
            true
        }
    }
}

public struct RepositoryRequestEvent: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let repositoryLabel: String
    public let isPrivateRepository: Bool
    public let kind: RepositoryRequestKind
    public let outcome: RepositoryRequestOutcome
    public let duration: TimeInterval
    public let transferBytes: Int64?
    public let httpStatus: Int?
    public let configurationPath: String?

    public init(
        id: String,
        repositoryLabel: String,
        isPrivateRepository: Bool? = nil,
        kind: RepositoryRequestKind,
        outcome: RepositoryRequestOutcome,
        duration: TimeInterval,
        transferBytes: Int64? = nil,
        httpStatus: Int? = nil,
        configurationPath: String? = nil,
        policy: RepositoryPrivacyPolicy = .init()
    ) {
        let sanitized = RepositoryAddressSanitizer.sanitize(repositoryLabel, policy: policy)
        self.id = id
        self.repositoryLabel = sanitized.label
        self.isPrivateRepository = isPrivateRepository.map { $0 || sanitized.isPrivate } ?? sanitized.isPrivate
        self.kind = kind
        self.outcome = outcome
        self.duration = duration
        self.transferBytes = transferBytes
        self.httpStatus = httpStatus
        self.configurationPath = configurationPath
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case repositoryLabel
        case isPrivateRepository
        case kind
        case outcome
        case duration
        case transferBytes
        case httpStatus
        case configurationPath
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawID = try container.decode(String.self, forKey: .id)
        let rawLabel = try container.decode(String.self, forKey: .repositoryLabel)
        let decodedPrivate = try container.decodeIfPresent(Bool.self, forKey: .isPrivateRepository)
        let kind = try container.decode(RepositoryRequestKind.self, forKey: .kind)
        let outcome = try container.decode(RepositoryRequestOutcome.self, forKey: .outcome)
        let duration = try container.decode(TimeInterval.self, forKey: .duration)
        let transferBytes = try container.decodeIfPresent(Int64.self, forKey: .transferBytes)
        let httpStatus = try container.decodeIfPresent(Int.self, forKey: .httpStatus)
        let configurationPath = try container.decodeIfPresent(String.self, forKey: .configurationPath)

        self.init(
            id: rawID,
            repositoryLabel: rawLabel,
            isPrivateRepository: decodedPrivate,
            kind: kind,
            outcome: outcome,
            duration: duration,
            transferBytes: transferBytes,
            httpStatus: httpStatus,
            configurationPath: configurationPath,
            policy: .init()
        )
    }
}

public struct RepositorySummary: Identifiable, Hashable, Sendable {
    public let id: String
    public let repositoryLabel: String
    public let isPrivateRepository: Bool
    public let requestCount: Int
    public let failureCount: Int
    public let totalDuration: TimeInterval
    public let p50Duration: TimeInterval?
    public let totalTransferBytes: Int64
    public let failuresByOutcome: [RepositoryRequestOutcome: Int]

    public init(
        repositoryLabel: String,
        isPrivateRepository: Bool,
        events: [RepositoryRequestEvent]
    ) {
        self.id = repositoryLabel
        self.repositoryLabel = repositoryLabel
        self.isPrivateRepository = isPrivateRepository
        self.requestCount = events.count

        var failures = 0
        var totalDur: TimeInterval = 0
        var totalBytes: Int64 = 0
        var outcomeCounts: [RepositoryRequestOutcome: Int] = [:]
        var durations: [TimeInterval] = []
        durations.reserveCapacity(events.count)

        for event in events {
            totalDur += event.duration
            durations.append(event.duration)
            if let bytes = event.transferBytes {
                totalBytes += bytes
            }
            if event.outcome.isFailure {
                failures += 1
                outcomeCounts[event.outcome, default: 0] += 1
            }
        }

        self.failureCount = failures
        self.totalDuration = totalDur
        self.totalTransferBytes = totalBytes
        self.failuresByOutcome = outcomeCounts

        if durations.isEmpty {
            self.p50Duration = nil
        } else {
            let sorted = durations.sorted()
            let mid = sorted.count / 2
            if sorted.count.isMultiple(of: 2) {
                self.p50Duration = (sorted[mid - 1] + sorted[mid]) / 2
            } else {
                self.p50Duration = sorted[mid]
            }
        }
    }
}

public struct RepositoryDelayReport: Hashable, Codable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let coverage: EvidenceState
    public let events: [RepositoryRequestEvent]
    public let summaries: [RepositorySummary]
    public let totalRequests: Int
    public let totalFailures: Int
    public let totalDuration: TimeInterval
    public let totalTransferBytes: Int64
    public let redactedPrivateAddressCount: Int
    public let redactedCredentialCount: Int
    public let redactedQueryCount: Int

    public init(
        schemaVersion: Int = currentSchemaVersion,
        coverage: EvidenceState,
        events: [RepositoryRequestEvent],
        redactedPrivateAddressCount: Int = 0,
        redactedCredentialCount: Int = 0,
        redactedQueryCount: Int = 0
    ) {
        self.schemaVersion = schemaVersion
        self.coverage = coverage
        self.events = events
        self.redactedPrivateAddressCount = redactedPrivateAddressCount
        self.redactedCredentialCount = redactedCredentialCount
        self.redactedQueryCount = redactedQueryCount

        var grouped: [String: (isPrivate: Bool, events: [RepositoryRequestEvent])] = [:]
        var failures = 0
        var durationSum: TimeInterval = 0
        var bytesSum: Int64 = 0

        for event in events {
            var entry = grouped[event.repositoryLabel] ?? (isPrivate: event.isPrivateRepository, events: [])
            entry.isPrivate = entry.isPrivate || event.isPrivateRepository
            entry.events.append(event)
            grouped[event.repositoryLabel] = entry

            if event.outcome.isFailure {
                failures += 1
            }
            durationSum += event.duration
            if let bytes = event.transferBytes {
                bytesSum += bytes
            }
        }

        self.summaries = grouped
            .map { label, entry in
                RepositorySummary(
                    repositoryLabel: label,
                    isPrivateRepository: entry.isPrivate,
                    events: entry.events
                )
            }
            .sorted { lhs, rhs in
                if lhs.totalDuration != rhs.totalDuration {
                    return lhs.totalDuration > rhs.totalDuration
                }
                return lhs.repositoryLabel < rhs.repositoryLabel
            }

        self.totalRequests = events.count
        self.totalFailures = failures
        self.totalDuration = durationSum
        self.totalTransferBytes = bytesSum
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case coverage
        case events
        case redactedPrivateAddressCount
        case redactedCredentialCount
        case redactedQueryCount
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        let coverage = try container.decode(EvidenceState.self, forKey: .coverage)
        let events = try container.decode([RepositoryRequestEvent].self, forKey: .events)
        let redactedPrivate = try container.decodeIfPresent(Int.self, forKey: .redactedPrivateAddressCount) ?? 0
        let redactedCreds = try container.decodeIfPresent(Int.self, forKey: .redactedCredentialCount) ?? 0
        let redactedQuery = try container.decodeIfPresent(Int.self, forKey: .redactedQueryCount) ?? 0

        self.init(
            schemaVersion: schemaVersion,
            coverage: coverage,
            events: events,
            redactedPrivateAddressCount: redactedPrivate,
            redactedCredentialCount: redactedCreds,
            redactedQueryCount: redactedQuery
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(coverage, forKey: .coverage)
        try container.encode(events, forKey: .events)
        try container.encode(redactedPrivateAddressCount, forKey: .redactedPrivateAddressCount)
        try container.encode(redactedCredentialCount, forKey: .redactedCredentialCount)
        try container.encode(redactedQueryCount, forKey: .redactedQueryCount)
    }
}

public enum RepositoryDelayParser: Sendable {
    private struct WireReport: Decodable {
        let schemaVersion: Int
        let coverage: EvidenceState
        let events: [WireEvent]
        let redactedPrivateAddressCount: Int?
        let redactedCredentialCount: Int?
        let redactedQueryCount: Int?
    }

    private struct WireEvent: Decodable {
        let id: String
        let repositoryUrl: String?
        let repositoryLabel: String?
        let isPrivateRepository: Bool?
        let kind: RepositoryRequestKind
        let outcome: RepositoryRequestOutcome
        let duration: TimeInterval
        let transferBytes: Int64?
        let httpStatus: Int?
        let configurationPath: String?
    }

    public static func parse(
        jsonData: Data,
        policy: RepositoryPrivacyPolicy = .init()
    ) throws -> RepositoryDelayReport {
        let wire: WireReport
        do {
            wire = try JSONDecoder().decode(WireReport.self, from: jsonData)
        } catch {
            throw GradleLensError.io("Invalid repository delay report JSON.")
        }

        guard wire.schemaVersion == RepositoryDelayReport.currentSchemaVersion else {
            throw GradleLensError.io(
                "Unsupported repository delay schema version \(wire.schemaVersion); expected \(RepositoryDelayReport.currentSchemaVersion)."
            )
        }

        if (wire.coverage == .empty || wire.coverage == .missing || wire.coverage == .disabled),
           !wire.events.isEmpty {
            throw GradleLensError.io(
                "Repository delay report declares coverage '\(wire.coverage.rawValue)' but contains \(wire.events.count) events."
            )
        }

        var sanitizedEvents: [RepositoryRequestEvent] = []
        sanitizedEvents.reserveCapacity(wire.events.count)
        var redactedPrivateCount = 0
        var redactedCredentialCount = 0
        var redactedQueryCount = 0

        for (index, rawEvent) in wire.events.enumerated() {
            let trimmedID = rawEvent.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedID.isEmpty else {
                throw GradleLensError.io("Repository request event \(index) has an empty id.")
            }

            guard rawEvent.duration.isFinite && rawEvent.duration >= 0 else {
                throw GradleLensError.io("Repository request event \(index) has a negative or non-finite duration.")
            }

            if let bytes = rawEvent.transferBytes, bytes < 0 {
                throw GradleLensError.io("Repository request event \(index) has a negative transferBytes value.")
            }

            if let status = rawEvent.httpStatus, !(100...599).contains(status) {
                throw GradleLensError.io("Repository request event \(index) has an invalid HTTP status \(status).")
            }

            let sourceAddress: String
            if let url = rawEvent.repositoryUrl, !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                sourceAddress = url
            } else if let label = rawEvent.repositoryLabel, !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                sourceAddress = label
            } else {
                throw GradleLensError.io("Repository request event \(index) is missing repositoryUrl or repositoryLabel.")
            }

            let sanitized = RepositoryAddressSanitizer.sanitize(sourceAddress, policy: policy)
            let isPrivate = (rawEvent.isPrivateRepository ?? false) || sanitized.isPrivate
            if isPrivate && !policy.allowPrivateRepositoryHosts {
                redactedPrivateCount += 1
            }
            if sanitized.redactedCredentials {
                redactedCredentialCount += 1
            }
            if sanitized.redactedQuery {
                redactedQueryCount += 1
            }

            sanitizedEvents.append(
                RepositoryRequestEvent(
                    id: trimmedID,
                    repositoryLabel: sanitized.label,
                    isPrivateRepository: isPrivate,
                    kind: rawEvent.kind,
                    outcome: rawEvent.outcome,
                    duration: rawEvent.duration,
                    transferBytes: rawEvent.transferBytes,
                    httpStatus: rawEvent.httpStatus,
                    configurationPath: rawEvent.configurationPath,
                    policy: policy
                )
            )
        }

        let finalRedactedPrivate = max(redactedPrivateCount, wire.redactedPrivateAddressCount ?? 0)
        let finalRedactedCreds = max(redactedCredentialCount, wire.redactedCredentialCount ?? 0)
        let finalRedactedQuery = max(redactedQueryCount, wire.redactedQueryCount ?? 0)

        return RepositoryDelayReport(
            schemaVersion: wire.schemaVersion,
            coverage: wire.coverage,
            events: sanitizedEvents,
            redactedPrivateAddressCount: finalRedactedPrivate,
            redactedCredentialCount: finalRedactedCreds,
            redactedQueryCount: finalRedactedQuery
        )
    }
}
