import Foundation

public enum BuildTrigger: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    case cli
    case ide
    case ci
    case scheduled
    case unknown

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .cli: "Terminal / CLI"
        case .ide: "IDE"
        case .ci: "CI"
        case .scheduled: "Scheduled"
        case .unknown: "Unknown"
        }
    }

    public static func parse(_ raw: String?) -> BuildTrigger {
        guard let normalized = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !normalized.isEmpty
        else {
            return .unknown
        }

        switch normalized {
        case "cli", "terminal":
            return .cli
        case "ide", "android-studio", "intellij":
            return .ide
        case "ci":
            return .ci
        case "scheduled", "cron":
            return .scheduled
        default:
            // Preserve unrecognized or future trigger labels strictly as .unknown.
            return .unknown
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try? container.decode(String.self)
        self = Self.parse(raw)
    }
}

public struct ApprovedCustomFieldPolicy: Hashable, Codable, Sendable {
    public static let maxFieldCount = 32
    public static let maxValueLength = 80
    public static let defaultApprovedKeys: Set<String> = [
        "variant",
        "flavor",
        "module_group",
        "ticket",
        "experiment",
        "env_tier",
    ]
    public static let sensitiveKeyKeywords: [String] = [
        "password",
        "token",
        "secret",
        "key",
        "credential",
        "auth",
        "cookie",
        "bearer",
        "signing",
        "private",
    ]
    public static let `default` = ApprovedCustomFieldPolicy(approvedKeys: defaultApprovedKeys)

    public let approvedKeys: Set<String>

    public init(approvedKeys: Set<String>) {
        self.approvedKeys = Set(
            approvedKeys
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { Self.isKeyFormatValid($0) && !Self.isSensitiveKeyName($0) }
        )
    }

    public func isApprovedKey(_ rawKey: String) -> Bool {
        let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard approvedKeys.contains(key),
              Self.isKeyFormatValid(key),
              !Self.isSensitiveKeyName(key)
        else {
            return false
        }
        return true
    }

    public func validateKey(_ rawKey: String) throws -> String {
        let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isKeyFormatValid(key) else {
            throw GradleLensError.io(
                "Custom field key '\(key)' must start with a letter and contain at most 40 letters, digits, '_', '.', or '-'."
            )
        }
        guard !Self.isSensitiveKeyName(key) else {
            throw GradleLensError.io(
                "Custom field key '\(key)' is blocked because its name matches a sensitive credential keyword."
            )
        }
        guard approvedKeys.contains(key) else {
            throw GradleLensError.io(
                "Custom field key '\(key)' is not in the approved custom field allowlist."
            )
        }
        return key
    }

    public func validateValue(_ rawValue: String) throws -> String {
        try Self.validateValueStructure(rawValue)
    }

    public func validate(key: String, value: String) throws -> (key: String, value: String) {
        let validKey = try validateKey(key)
        let validValue = try validateValue(value)
        return (validKey, validValue)
    }

    public func sanitizedFields(_ fields: [String: String]) -> [String: String] {
        var result: [String: String] = [:]
        for key in fields.keys.sorted() {
            guard result.count < Self.maxFieldCount else { break }
            guard let rawValue = fields[key],
                  let valid = try? validate(key: key, value: rawValue)
            else {
                continue
            }
            result[valid.key] = valid.value
        }
        return result
    }

    static func sanitizedFieldsStructurally(_ fields: [String: String]) -> [String: String] {
        var result: [String: String] = [:]
        for key in fields.keys.sorted() {
            guard result.count < maxFieldCount else { break }
            let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isKeyFormatValid(trimmedKey),
                  !isSensitiveKeyName(trimmedKey),
                  let rawValue = fields[key],
                  let validValue = try? validateValueStructure(rawValue)
            else {
                continue
            }
            result[trimmedKey] = validValue
        }
        return result
    }

    static func isKeyFormatValid(_ key: String) -> Bool {
        key.range(of: keyPattern, options: .regularExpression) != nil
    }

    static func isSensitiveKeyName(_ key: String) -> Bool {
        let lowered = key.lowercased()
        return sensitiveKeyKeywords.contains { lowered.contains($0) }
    }

    private static func validateValueStructure(_ rawValue: String) throws -> String {
        // Reject newlines and control characters before trimming so trailing line breaks fail closed.
        let hasForbiddenControl = rawValue.unicodeScalars.contains { scalar in
            CharacterSet.newlines.contains(scalar) || CharacterSet.controlCharacters.contains(scalar)
        }
        guard !hasForbiddenControl else {
            throw GradleLensError.io("Custom field value must be a single line without control characters.")
        }

        let value = rawValue.trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty else {
            throw GradleLensError.io("Custom field value must not be empty.")
        }
        guard value.count <= maxValueLength else {
            throw GradleLensError.io("Custom field value must be at most \(maxValueLength) characters.")
        }

        let redaction = DiagnosticRedactor.redactAll(value)
        guard redaction.count == 0 else {
            throw GradleLensError.io(
                "Custom field value was rejected because it matches a sensitive pattern (\(redaction.categories.map(\.displayName).sorted().joined(separator: ", ")))."
            )
        }

        if value.range(of: standaloneAuthPattern, options: .regularExpression) != nil {
            throw GradleLensError.io(
                "Custom field value was rejected because it appears to contain an authentication token."
            )
        }

        return value
    }

    private static let keyPattern = #"^[a-zA-Z][a-zA-Z0-9_.-]{0,39}$"#
    private static let standaloneAuthPattern = #"(?i)^(?:bearer|basic|digest)\s+\S+"#
}

public struct BuildContextMetadata: Identifiable, Hashable, Codable, Sendable {
    public static let maxTagCount = 32
    public static let maxCustomFieldCount = ApprovedCustomFieldPolicy.maxFieldCount

    public let runID: UUID
    public var id: UUID { runID }
    public let tags: [String]
    public let customFields: [String: String]
    public let trigger: BuildTrigger

    public init(
        runID: UUID,
        tags: [String] = [],
        customFields: [String: String] = [:],
        trigger: BuildTrigger = .unknown,
        policy: ApprovedCustomFieldPolicy = .default
    ) {
        self.runID = runID
        self.tags = Self.normalizeTags(tags)
        self.customFields = policy.sanitizedFields(customFields)
        self.trigger = trigger
    }

    init(
        structurallyValidatedRunID runID: UUID,
        tags: [String],
        customFields: [String: String],
        trigger: BuildTrigger
    ) {
        self.runID = runID
        self.tags = Self.normalizeTags(tags)
        self.customFields = ApprovedCustomFieldPolicy.sanitizedFieldsStructurally(customFields)
        self.trigger = trigger
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let runID = try container.decode(UUID.self, forKey: .runID)
        let rawTags = try container.decodeIfPresent([String].self, forKey: .tags) ?? []
        let rawFields = try container.decodeIfPresent([String: String].self, forKey: .customFields) ?? [:]
        let trigger = try container.decodeIfPresent(BuildTrigger.self, forKey: .trigger) ?? .unknown
        self.init(
            structurallyValidatedRunID: runID,
            tags: rawTags,
            customFields: rawFields,
            trigger: trigger
        )
    }

    public static func normalizeTag(_ raw: String) -> String? {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard normalized.range(of: tagPattern, options: .regularExpression) != nil else {
            return nil
        }
        return normalized
    }

    public static func normalizeTags(_ rawTags: [String]) -> [String] {
        let unique = Set(rawTags.compactMap(normalizeTag))
        return Array(unique.sorted().prefix(maxTagCount))
    }

    private static let tagPattern = #"^[a-z0-9][a-z0-9_.:-]{0,39}$"#
}

public struct BuildContextFilter: Hashable, Sendable {
    public var requiredTags: Set<String>
    public var trigger: BuildTrigger?
    public var customFieldKey: String?
    public var customFieldValue: String?
    public var searchText: String
    public var matchBothSides: Bool

    public init(
        requiredTags: Set<String> = [],
        trigger: BuildTrigger? = nil,
        customFieldKey: String? = nil,
        customFieldValue: String? = nil,
        searchText: String = "",
        matchBothSides: Bool = false
    ) {
        self.requiredTags = Set(requiredTags.compactMap(BuildContextMetadata.normalizeTag))
        self.trigger = trigger
        self.customFieldKey = customFieldKey
        self.customFieldValue = customFieldValue
        self.searchText = searchText
        self.matchBothSides = matchBothSides
    }

    public var isEmpty: Bool {
        normalizedRequiredTags.isEmpty
            && trigger == nil
            && trimmedCustomFieldKey == nil
            && trimmedCustomFieldValue == nil
            && trimmedSearchText == nil
    }

    public func matches(run: BuildRecord, metadata: BuildContextMetadata?) -> Bool {
        let tagsToRequire = normalizedRequiredTags
        if !tagsToRequire.isEmpty {
            let runTags = Set(metadata?.tags ?? [])
            guard tagsToRequire.isSubset(of: runTags) else { return false }
        }

        if let expectedTrigger = trigger {
            let actualTrigger = metadata?.trigger ?? .unknown
            guard actualTrigger == expectedTrigger else { return false }
        }

        if let key = trimmedCustomFieldKey {
            guard let actualValue = metadata?.customFields[key] else { return false }
            if let expectedValue = trimmedCustomFieldValue {
                guard actualValue.localizedCaseInsensitiveCompare(expectedValue) == .orderedSame else {
                    return false
                }
            }
        } else if let expectedValue = trimmedCustomFieldValue {
            guard let fields = metadata?.customFields,
                  fields.values.contains(where: { $0.localizedCaseInsensitiveContains(expectedValue) })
            else {
                return false
            }
        }

        if let query = trimmedSearchText {
            guard runMatchesSearch(query, run: run, metadata: metadata) else { return false }
        }

        return true
    }

    public func filterRuns(_ runs: [BuildRecord], metadata: [UUID: BuildContextMetadata]) -> [BuildRecord] {
        guard !isEmpty else { return runs }
        return runs.filter { matches(run: $0, metadata: metadata[$0.id]) }
    }

    public func filterComparisons(
        _ comparisons: [BuildComparison],
        metadata: [UUID: BuildContextMetadata]
    ) -> [BuildComparison] {
        guard !isEmpty else { return comparisons }
        return comparisons.filter { comparison in
            let baselineMatches = matches(run: comparison.baseline, metadata: metadata[comparison.baseline.id])
            let candidateMatches = matches(run: comparison.candidate, metadata: metadata[comparison.candidate.id])
            return matchBothSides ? (baselineMatches && candidateMatches) : (baselineMatches || candidateMatches)
        }
    }

    private var normalizedRequiredTags: Set<String> {
        Set(requiredTags.compactMap { tag in
            let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return trimmed.isEmpty ? nil : trimmed
        })
    }

    private var trimmedCustomFieldKey: String? {
        guard let raw = customFieldKey?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        return raw
    }

    private var trimmedCustomFieldValue: String? {
        guard let raw = customFieldValue?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        return raw
    }

    private var trimmedSearchText: String? {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func runMatchesSearch(_ query: String, run: BuildRecord, metadata: BuildContextMetadata?) -> Bool {
        if run.requestedTasks.contains(where: { $0.localizedCaseInsensitiveContains(query) }) { return true }
        if run.requestedTasksLabel.localizedCaseInsensitiveContains(query) { return true }
        if let branch = run.gitBranch, branch.localizedCaseInsensitiveContains(query) { return true }
        if let commit = run.gitCommit, commit.localizedCaseInsensitiveContains(query) { return true }
        if let version = run.gradleVersion, version.localizedCaseInsensitiveContains(query) { return true }
        if run.projectID.localizedCaseInsensitiveContains(query) { return true }
        if let metadata {
            if metadata.trigger.rawValue.localizedCaseInsensitiveContains(query) { return true }
            if metadata.trigger.displayName.localizedCaseInsensitiveContains(query) { return true }
            if metadata.tags.contains(where: { $0.localizedCaseInsensitiveContains(query) }) { return true }
            if metadata.customFields.contains(where: {
                $0.key.localizedCaseInsensitiveContains(query) || $0.value.localizedCaseInsensitiveContains(query)
            }) {
                return true
            }
        }
        return false
    }
}
