import Foundation

public enum DeepLinkError: Error, Sendable, Equatable, LocalizedError {
    case unsupportedScheme(String)
    case invalidURL(String)
    case invalidIdentifier(String)
    case invalidParameter(name: String, reason: String)
    case forbiddenParameter(String)
    case invalidLineRange(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedScheme(let scheme):
            "Unsupported link scheme '\(scheme)'. Only \(DeepLink.scheme):// links are accepted."
        case .invalidURL(let reason):
            "Invalid GradleLens link: \(reason)"
        case .invalidIdentifier(let name):
            "Invalid or missing identifier for '\(name)'."
        case .invalidParameter(let name, let reason):
            "Invalid parameter '\(name)': \(reason)"
        case .forbiddenParameter(let name):
            "Parameter '\(name)' is not permitted in GradleLens links."
        case .invalidLineRange(let reason):
            "Invalid console line range: \(reason)"
        }
    }
}

public enum DeepLinkTarget: Hashable, Sendable {
    case run(runID: UUID)
    case comparison(baselineID: UUID, candidateID: UUID)
    case task(runID: UUID, taskPath: String)
    case test(runID: UUID, caseKey: String)
    case consoleRange(runID: UUID, entryID: UUID, startLine: Int, endLine: Int)
}

public enum DeepLink {
    public static let scheme = "gradlelens"
    public static let maxQueryValueLength = 512
    public static let maxConsoleLineRange = 1_000

    private static let queryValueAllowed = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    private static let forbiddenParameterNames: Set<String> = [
        "file",
        "projectpath",
        "project",
        "dir",
        "directory",
        "cmd",
        "command",
        "exec",
        "url",
        "script",
        "args",
        "target",
    ]

    public static func url(for target: DeepLinkTarget) -> URL {
        var components = URLComponents()
        components.scheme = scheme

        switch target {
        case .run(let runID):
            components.host = "run"
            components.path = "/\(runID.uuidString.lowercased())"

        case .comparison(let baselineID, let candidateID):
            components.host = "compare"
            components.percentEncodedQuery = queryString([
                ("a", baselineID.uuidString.lowercased()),
                ("b", candidateID.uuidString.lowercased()),
            ])

        case .task(let runID, let taskPath):
            components.host = "run"
            components.path = "/\(runID.uuidString.lowercased())/task"
            components.percentEncodedQuery = queryString([
                ("path", taskPath),
            ])

        case .test(let runID, let caseKey):
            components.host = "run"
            components.path = "/\(runID.uuidString.lowercased())/test"
            components.percentEncodedQuery = queryString([
                ("case", caseKey),
            ])

        case .consoleRange(let runID, let entryID, let startLine, let endLine):
            components.host = "run"
            components.path = "/\(runID.uuidString.lowercased())/console"
            components.percentEncodedQuery = queryString([
                ("entry", entryID.uuidString.lowercased()),
                ("start", String(startLine)),
                ("end", String(endLine)),
            ])
        }

        guard let url = components.url else {
            preconditionFailure("Unable to construct gradlelens:// URL for target")
        }
        return url
    }

    public static func parse(_ url: URL) throws -> DeepLinkTarget {
        guard let rawScheme = url.scheme, !rawScheme.isEmpty else {
            throw DeepLinkError.unsupportedScheme("")
        }
        guard rawScheme.lowercased() == scheme else {
            throw DeepLinkError.unsupportedScheme(rawScheme)
        }

        let rawString = url.absoluteString
        if containsControlCharacters(rawString) {
            throw DeepLinkError.invalidURL("Control characters are not allowed.")
        }

        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw DeepLinkError.invalidURL("Malformed URL components.")
        }

        guard components.user == nil, components.password == nil, components.port == nil else {
            throw DeepLinkError.invalidURL("User info and ports are not allowed.")
        }
        guard components.fragment == nil else {
            throw DeepLinkError.invalidURL("URL fragments are not allowed.")
        }
        guard let host = components.host?.lowercased(), !host.isEmpty else {
            throw DeepLinkError.invalidURL("Missing host.")
        }

        let encodedPath = components.percentEncodedPath
        if encodedPath != components.path
            || encodedPath.contains("..")
            || encodedPath.contains("//")
            || encodedPath.contains("\\")
        {
            throw DeepLinkError.invalidURL("Path contains disallowed characters or traversal.")
        }

        let queryMap = try parseQueryMap(from: components)

        switch host {
        case "compare":
            guard components.path.isEmpty else {
                throw DeepLinkError.invalidURL("Comparison links must not include a path.")
            }
            try validateAllowedParameters(queryMap, allowed: ["a", "b"])
            let baselineID = try parseUUID(queryMap["a"], name: "a")
            let candidateID = try parseUUID(queryMap["b"], name: "b")
            return .comparison(baselineID: baselineID, candidateID: candidateID)

        case "run":
            let segments = try parseRunPathSegments(components.path)
            let runID = try parseUUID(segments[0], name: "runID")

            if segments.count == 1 {
                try validateAllowedParameters(queryMap, allowed: [])
                return .run(runID: runID)
            }

            switch segments[1] {
            case "task":
                try validateAllowedParameters(queryMap, allowed: ["path"])
                guard let taskPath = queryMap["path"] else {
                    throw DeepLinkError.invalidParameter(name: "path", reason: "Missing task path.")
                }
                try validateTaskPath(taskPath)
                return .task(runID: runID, taskPath: taskPath)

            case "test":
                try validateAllowedParameters(queryMap, allowed: ["case"])
                guard let caseKey = queryMap["case"] else {
                    throw DeepLinkError.invalidParameter(name: "case", reason: "Missing test case key.")
                }
                try validateCaseKey(caseKey)
                return .test(runID: runID, caseKey: caseKey)

            case "console":
                try validateAllowedParameters(queryMap, allowed: ["entry", "start", "end"])
                let entryID = try parseUUID(queryMap["entry"], name: "entry")
                let startLine = try parsePositiveInt(queryMap["start"], name: "start")
                let endLine = try parsePositiveInt(queryMap["end"], name: "end")
                try validateLineRange(start: startLine, end: endLine)
                return .consoleRange(runID: runID, entryID: entryID, startLine: startLine, endLine: endLine)

            default:
                throw DeepLinkError.invalidURL("Unknown run action '\(segments[1])'.")
            }

        default:
            throw DeepLinkError.invalidURL("Unsupported action '\(host)'.")
        }
    }

    private static func queryString(_ items: [(String, String)]) -> String {
        items.map { key, value in
            "\(encodeQueryValue(key))=\(encodeQueryValue(value))"
        }.joined(separator: "&")
    }

    private static func encodeQueryValue(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: queryValueAllowed) ?? ""
    }

    private static func parseRunPathSegments(_ path: String) throws -> [String] {
        guard path.hasPrefix("/"), path.count > 1, !path.hasSuffix("/") else {
            throw DeepLinkError.invalidURL("Run links must specify a run UUID.")
        }
        let segments = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard segments.count == 1 || segments.count == 2 else {
            throw DeepLinkError.invalidURL("Unexpected path depth in run link.")
        }
        for segment in segments {
            guard !segment.isEmpty, segment != ".", segment != ".." else {
                throw DeepLinkError.invalidURL("Invalid path segment.")
            }
        }
        return segments
    }

    private static func parseQueryMap(from components: URLComponents) throws -> [String: String] {
        if let rawQuery = components.percentEncodedQuery {
            let maxTotalRaw = (maxQueryValueLength * 3 + 32) * 4
            guard rawQuery.utf8.count <= maxTotalRaw else {
                throw DeepLinkError.invalidURL("Query string exceeds maximum allowed size.")
            }
        }

        guard let items = components.queryItems else { return [:] }
        var map: [String: String] = [:]
        map.reserveCapacity(items.count)

        for item in items {
            let key = item.name
            if containsControlCharacters(key) {
                throw DeepLinkError.invalidParameter(name: key, reason: "Control characters are not allowed.")
            }
            if map[key] != nil {
                throw DeepLinkError.invalidParameter(name: key, reason: "Duplicate parameter is not allowed.")
            }
            guard let value = item.value else {
                throw DeepLinkError.invalidParameter(name: key, reason: "Parameter value is required.")
            }
            if value.count > maxQueryValueLength {
                throw DeepLinkError.invalidParameter(
                    name: key,
                    reason: "Exceeds maximum length of \(maxQueryValueLength) characters."
                )
            }
            if containsControlCharacters(value) {
                throw DeepLinkError.invalidParameter(name: key, reason: "Control characters are not allowed.")
            }
            map[key] = value
        }
        return map
    }

    private static func validateAllowedParameters(_ map: [String: String], allowed: Set<String>) throws {
        for key in map.keys.sorted() {
            if !allowed.contains(key) {
                if forbiddenParameterNames.contains(key.lowercased()) || key.lowercased() == "path" {
                    throw DeepLinkError.forbiddenParameter(key)
                }
                throw DeepLinkError.invalidParameter(name: key, reason: "Unexpected parameter.")
            }
        }
    }

    private static func parseUUID(_ value: String?, name: String) throws -> UUID {
        guard let value, value.count == 36, let uuid = UUID(uuidString: value) else {
            throw DeepLinkError.invalidIdentifier(name)
        }
        return uuid
    }

    private static func parsePositiveInt(_ value: String?, name: String) throws -> Int {
        guard let value, !value.isEmpty, value.utf8.allSatisfy({ (0x30...0x39).contains($0) }) else {
            throw DeepLinkError.invalidLineRange("Parameter '\(name)' must be a positive integer.")
        }
        guard let number = Int(value), number >= 1 else {
            throw DeepLinkError.invalidLineRange("Parameter '\(name)' must be >= 1.")
        }
        return number
    }

    private static func validateLineRange(start: Int, end: Int) throws {
        guard start >= 1 else {
            throw DeepLinkError.invalidLineRange("Start line must be >= 1.")
        }
        guard end >= start else {
            throw DeepLinkError.invalidLineRange("End line must be >= start line.")
        }
        let (delta, overflow) = end.subtractingReportingOverflow(start)
        guard !overflow, delta < maxConsoleLineRange else {
            throw DeepLinkError.invalidLineRange("Line range must not exceed \(maxConsoleLineRange) lines.")
        }
    }

    private static func validateTaskPath(_ path: String) throws {
        guard !path.isEmpty else {
            throw DeepLinkError.invalidParameter(name: "path", reason: "Task path cannot be empty.")
        }
        guard path.hasPrefix(":") else {
            throw DeepLinkError.invalidParameter(name: "path", reason: "Task path must be a Gradle task path starting with ':'.")
        }
        try rejectPathInjection(path, parameterName: "path")
        if path.contains(where: \.isWhitespace) {
            throw DeepLinkError.invalidParameter(name: "path", reason: "Task path cannot contain whitespace.")
        }
    }

    private static func validateCaseKey(_ caseKey: String) throws {
        guard !caseKey.isEmpty else {
            throw DeepLinkError.invalidParameter(name: "case", reason: "Test case key cannot be empty.")
        }
        try rejectPathInjection(caseKey, parameterName: "case")
        let parts = caseKey.split(separator: "#", maxSplits: 3, omittingEmptySubsequences: false)
        guard (parts.count == 3 || parts.count == 4), parts.allSatisfy({ !$0.isEmpty }) else {
            throw DeepLinkError.invalidParameter(
                name: "case",
                reason: "Test case key must match 'taskPath#suiteName#className#testName' or legacy 'taskPath#className#testName'."
            )
        }
        guard parts[0].hasPrefix(":") else {
            throw DeepLinkError.invalidParameter(
                name: "case",
                reason: "Test task path must start with ':'."
            )
        }
    }

    private static func rejectPathInjection(_ value: String, parameterName: String) throws {
        if value.contains("..")
            || value.contains("/")
            || value.contains("\\")
            || value.contains("://")
            || value.hasPrefix("~")
        {
            throw DeepLinkError.invalidParameter(
                name: parameterName,
                reason: "Filesystem paths and traversal sequences are not permitted."
            )
        }
    }

    private static func containsControlCharacters(_ value: String) -> Bool {
        value.unicodeScalars.contains { scalar in
            scalar.value < 0x20 || scalar.value == 0x7F
        }
    }
}
