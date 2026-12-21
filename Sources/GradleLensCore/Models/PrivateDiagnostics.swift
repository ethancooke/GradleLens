import Foundation

public enum DiagnosticKind: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    case consoleOutput
    case assertion
    case stackTrace

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .consoleOutput: "Console output"
        case .assertion: "Test assertions"
        case .stackTrace: "Stack traces"
        }
    }

    public var disclosure: String {
        switch self {
        case .consoleOutput:
            "Opt-in redacted lines from Gradle stdout/stderr. May still contain project or task identifiers."
        case .assertion:
            "Opt-in redacted assertion messages from failed tests. Values in custom messages may not match known secret patterns."
        case .stackTrace:
            "Opt-in redacted stack frames from failures. Package, class, and method names remain visible."
        }
    }
}

public enum RedactionCategory: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    case privateKey
    case bearerToken
    case urlCredentials
    case cloudOrApiToken
    case credentials
    case homePath

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .privateKey: "Private key"
        case .bearerToken: "Auth header"
        case .urlCredentials: "URL credentials"
        case .cloudOrApiToken: "Cloud / API token"
        case .credentials: "Credentials"
        case .homePath: "Home path"
        }
    }
}

public struct PrivateDiagnosticsPolicy: Hashable, Codable, Sendable {
    public static let retentionDaysRange = 0...90
    public static let maxBytesPerEntryRange = 1_024...262_144
    public static let maxTotalBytesRange = 65_536...(50 * 1024 * 1024)
    public static let defaultOff = PrivateDiagnosticsPolicy()

    public var captureConsoleOutput: Bool
    public var captureAssertions: Bool
    public var captureStackTraces: Bool
    public var retentionDays: Int {
        didSet { retentionDays = Self.clamp(retentionDays, to: Self.retentionDaysRange) }
    }
    public var maxBytesPerEntry: Int {
        didSet { maxBytesPerEntry = Self.clamp(maxBytesPerEntry, to: Self.maxBytesPerEntryRange) }
    }
    public var maxTotalBytes: Int {
        didSet { maxTotalBytes = Self.clamp(maxTotalBytes, to: Self.maxTotalBytesRange) }
    }
    public var searchableLineLinksEnabled: Bool

    public init(
        captureConsoleOutput: Bool = false,
        captureAssertions: Bool = false,
        captureStackTraces: Bool = false,
        retentionDays: Int = 7,
        maxBytesPerEntry: Int = 65_536,
        maxTotalBytes: Int = 10 * 1024 * 1024,
        searchableLineLinksEnabled: Bool = false
    ) {
        self.captureConsoleOutput = captureConsoleOutput
        self.captureAssertions = captureAssertions
        self.captureStackTraces = captureStackTraces
        self.retentionDays = Self.clamp(retentionDays, to: Self.retentionDaysRange)
        self.maxBytesPerEntry = Self.clamp(maxBytesPerEntry, to: Self.maxBytesPerEntryRange)
        self.maxTotalBytes = Self.clamp(maxTotalBytes, to: Self.maxTotalBytesRange)
        self.searchableLineLinksEnabled = searchableLineLinksEnabled
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            captureConsoleOutput: try container.decodeIfPresent(Bool.self, forKey: .captureConsoleOutput) ?? false,
            captureAssertions: try container.decodeIfPresent(Bool.self, forKey: .captureAssertions) ?? false,
            captureStackTraces: try container.decodeIfPresent(Bool.self, forKey: .captureStackTraces) ?? false,
            retentionDays: try container.decodeIfPresent(Int.self, forKey: .retentionDays) ?? 7,
            maxBytesPerEntry: try container.decodeIfPresent(Int.self, forKey: .maxBytesPerEntry) ?? 65_536,
            maxTotalBytes: try container.decodeIfPresent(Int.self, forKey: .maxTotalBytes) ?? (10 * 1024 * 1024),
            searchableLineLinksEnabled: try container.decodeIfPresent(Bool.self, forKey: .searchableLineLinksEnabled) ?? false
        )
    }

    public var anyEnabled: Bool {
        captureConsoleOutput || captureAssertions || captureStackTraces
    }

    public var isSessionOnly: Bool {
        retentionDays == 0
    }

    public var effectiveSearchableLineLinksEnabled: Bool {
        anyEnabled && searchableLineLinksEnabled
    }

    public func allows(_ kind: DiagnosticKind) -> Bool {
        switch kind {
        case .consoleOutput: captureConsoleOutput
        case .assertion: captureAssertions
        case .stackTrace: captureStackTraces
        }
    }

    public func expirationDate(from now: Date) -> Date? {
        guard retentionDays > 0 else { return nil }
        return now.addingTimeInterval(TimeInterval(retentionDays) * 86_400)
    }

    private static func clamp(_ value: Int, to range: ClosedRange<Int>) -> Int {
        min(max(value, range.lowerBound), range.upperBound)
    }
}

public struct RedactionPreview: Hashable, Sendable {
    public let redactedText: String
    public let redactionCount: Int
    public let categoriesRedacted: Set<RedactionCategory>
    public let wasTruncated: Bool
    public let originalBytes: Int
    public let storedBytes: Int
}

public struct RedactedLineLink: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let entryID: UUID
    public let runID: UUID
    public let kind: DiagnosticKind
    public let lineNumber: Int
    public let lineText: String

    public init(entryID: UUID, runID: UUID, kind: DiagnosticKind, lineNumber: Int, lineText: String) {
        self.id = "\(entryID.uuidString):\(lineNumber)"
        self.entryID = entryID
        self.runID = runID
        self.kind = kind
        self.lineNumber = lineNumber
        self.lineText = lineText
    }
}

public struct RedactedDiagnosticEntry: Identifiable, Hashable, Codable, Sendable {
    public let id: UUID
    public let runID: UUID
    public let projectID: String
    public let kind: DiagnosticKind
    public let capturedAt: Date
    public let expiresAt: Date?
    public let redactedText: String
    public let redactionCount: Int
    public let wasTruncated: Bool
    public let byteCount: Int
    public let searchableLines: [RedactedLineLink]

    public init(
        id: UUID,
        runID: UUID,
        projectID: String,
        kind: DiagnosticKind,
        capturedAt: Date,
        expiresAt: Date?,
        redactedText: String,
        redactionCount: Int,
        wasTruncated: Bool,
        byteCount: Int,
        searchableLines: [RedactedLineLink]
    ) {
        self.id = id
        self.runID = runID
        self.projectID = projectID
        self.kind = kind
        self.capturedAt = capturedAt
        self.expiresAt = expiresAt
        self.redactedText = redactedText
        self.redactionCount = redactionCount
        self.wasTruncated = wasTruncated
        self.byteCount = byteCount
        self.searchableLines = searchableLines
    }

    public func sanitizedForExport() -> RedactedDiagnosticEntry {
        let reRedacted = DiagnosticRedactor.redactAll(redactedText)
        let exportProjectID = Self.basename(of: projectID)
        let safeLines = searchableLines.map { line in
            RedactedLineLink(
                entryID: id,
                runID: runID,
                kind: kind,
                lineNumber: line.lineNumber,
                lineText: DiagnosticRedactor.redactAll(line.lineText).text
            )
        }
        return RedactedDiagnosticEntry(
            id: id,
            runID: runID,
            projectID: exportProjectID,
            kind: kind,
            capturedAt: capturedAt,
            expiresAt: expiresAt,
            redactedText: reRedacted.text,
            redactionCount: redactionCount + reRedacted.count,
            wasTruncated: wasTruncated,
            byteCount: reRedacted.text.utf8.count,
            searchableLines: safeLines
        )
    }

    private static func basename(of projectID: String) -> String {
        let trimmed = projectID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "project" }
        if trimmed.hasPrefix("/") || trimmed.contains("/") {
            let name = URL(fileURLWithPath: trimmed).lastPathComponent
            return name.isEmpty || name == "/" ? "project" : name
        }
        return trimmed
    }
}

public enum DiagnosticRedactor {
    private struct Rule: @unchecked Sendable {
        let category: RedactionCategory
        let regex: NSRegularExpression
        let template: String

        init(_ category: RedactionCategory, pattern: String, template: String) {
            self.category = category
            self.regex = try! NSRegularExpression(pattern: pattern, options: [])
            self.template = template
        }
    }

    // Order is intentional: structural blocks (PEM, headers, full URLs) and distinct
    // token prefixes run before generic key-value rules so no fragment leaks.
    private static let rules: [Rule] = [
        Rule(
            .privateKey,
            pattern: #"(?s)-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----.*?(?:-----END [A-Z0-9 ]*PRIVATE KEY-----|$)"#,
            template: "[REDACTED_PRIVATE_KEY]"
        ),
        Rule(
            .bearerToken,
            pattern: #"(?i)(authorization\s*[:=]\s*)(?:bearer|basic|digest|token)\s+[^\s"',;)]+"#,
            template: "$1[REDACTED_AUTH]"
        ),
        Rule(
            .urlCredentials,
            pattern: #"[A-Za-z][A-Za-z0-9+.-]*://[^\s/@:'"]+:[^\s/@'"]+@[^\s"'<>)]+"#,
            template: "[REDACTED_URL]"
        ),
        Rule(
            .urlCredentials,
            pattern: #"(?i)\?(?:[^#\s"'<>]*?(?:token|key|secret|password|passwd|auth|sig|signature|access_token|api_key|apikey|client_secret|credential|session|code)=[^#\s"'<>]*)"#,
            template: "[REDACTED_QUERY]"
        ),
        Rule(
            .cloudOrApiToken,
            pattern: #"\beyJ[A-Za-z0-9_-]+\.eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\b"#,
            template: "[REDACTED_TOKEN]"
        ),
        Rule(
            .cloudOrApiToken,
            pattern: #"\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{16,}\b"#,
            template: "[REDACTED_TOKEN]"
        ),
        Rule(
            .cloudOrApiToken,
            pattern: #"\bgithub_pat_[A-Za-z0-9_]{20,}\b"#,
            template: "[REDACTED_TOKEN]"
        ),
        Rule(
            .cloudOrApiToken,
            pattern: #"\bAKIA[0-9A-Z]{16}\b"#,
            template: "[REDACTED_TOKEN]"
        ),
        Rule(
            .cloudOrApiToken,
            pattern: #"\bsk-[A-Za-z0-9_-]{16,}\b"#,
            template: "[REDACTED_TOKEN]"
        ),
        Rule(
            .cloudOrApiToken,
            pattern: #"\bAIza[0-9A-Za-z_-]{20,}\b"#,
            template: "[REDACTED_TOKEN]"
        ),
        Rule(
            .credentials,
            pattern: #"(?i)(?<![A-Za-z0-9])((?:-[PD])?(?:[A-Za-z0-9_.-]*?(?:password|passwd|secret|token|credential|signing_?key|private_?key|api_?key|client_?secret|set-cookie|cookie)|(?:[A-Za-z0-9_.-]*?auth(?!or|entic)))["']?\s*[:=]\s*)(?!\[REDACTED(?:_[A-Z_]+)?\])(?:"[^"]*"|'[^']*'|[^\s,;)}\]]+)"#,
            template: "$1[REDACTED]"
        ),
        Rule(
            .homePath,
            pattern: #"/Users/[^/\s:"'<>)]+"#,
            template: "~"
        ),
    ]

    // A free-form path has no reliable end delimiter. Spaces, quotes and parentheses
    // can all belong to the filename. Keep only the safe prefix of that field.
    private static let portableExportRules: [Rule] = [
        Rule(
            .homePath,
            pattern: #"(?is)(?<![\p{L}\p{N}_.\-/\\])(?:file:/|~[\\/]|[A-Z]:[\\/]|\\\\|/(?!\s|$)).*"#,
            template: "[REDACTED_PATH]"
        )
    ] + Array(rules.dropLast())

    public static func preview(_ rawText: String, maxBytes: Int) -> RedactionPreview {
        let originalBytes = rawText.utf8.count
        let result = redactAll(rawText)
        let cap = max(1, maxBytes)
        let (bounded, wasTruncated) = truncateUTF8(result.text, maxBytes: cap)
        return RedactionPreview(
            redactedText: bounded,
            redactionCount: result.count,
            categoriesRedacted: result.categories,
            wasTruncated: wasTruncated,
            originalBytes: originalBytes,
            storedBytes: bounded.utf8.count
        )
    }

    public static func buildLineLinks(
        from redactedText: String,
        entryID: UUID,
        runID: UUID,
        kind: DiagnosticKind
    ) -> [RedactedLineLink] {
        let lines = redactedText.split(separator: "\n", omittingEmptySubsequences: false)
        var links: [RedactedLineLink] = []
        links.reserveCapacity(lines.count)
        for (index, rawLine) in lines.enumerated() {
            let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : String(rawLine)
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            links.append(
                RedactedLineLink(
                    entryID: entryID,
                    runID: runID,
                    kind: kind,
                    lineNumber: index + 1,
                    lineText: line
                )
            )
        }
        return links
    }

    static func redactAll(_ text: String) -> (text: String, count: Int, categories: Set<RedactionCategory>) {
        apply(rules, to: text)
    }

    static func redactForPortableExport(_ text: String) -> (text: String, count: Int, categories: Set<RedactionCategory>) {
        guard !text.isEmpty else { return ("", 0, []) }
        return apply(portableExportRules, to: text)
    }

    private static func apply(_ ruleSet: [Rule], to text: String) -> (text: String, count: Int, categories: Set<RedactionCategory>) {
        guard !text.isEmpty else { return ("", 0, []) }
        var current = text
        var totalMatches = 0
        var categories: Set<RedactionCategory> = []

        for rule in ruleSet {
            let mutable = NSMutableString(string: current)
            let range = NSRange(location: 0, length: mutable.length)
            let count = rule.regex.replaceMatches(in: mutable, options: [], range: range, withTemplate: rule.template)
            if count > 0 {
                current = mutable as String
                totalMatches += count
                categories.insert(rule.category)
            }
        }
        return (current, totalMatches, categories)
    }

    private static func truncateUTF8(_ text: String, maxBytes: Int) -> (text: String, wasTruncated: Bool) {
        let bytes = Array(text.utf8)
        guard bytes.count > maxBytes else { return (text, false) }
        var end = maxBytes
        while end > 0 {
            if let valid = String(bytes: bytes[..<end], encoding: .utf8) {
                return (valid, true)
            }
            end -= 1
        }
        return ("", true)
    }
}
