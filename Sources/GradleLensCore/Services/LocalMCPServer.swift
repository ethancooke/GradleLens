import Foundation

public enum MCPJSONValue: Sendable, Hashable, Codable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([MCPJSONValue])
    case object([String: MCPJSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int.self) {
            self = .int(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([MCPJSONValue].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: MCPJSONValue].self) {
            self = .object(value)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value.")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case .bool(let value):
            try container.encode(value)
        case .int(let value):
            try container.encode(value)
        case .double(let value):
            try container.encode(value)
        case .string(let value):
            try container.encode(value)
        case .array(let value):
            try container.encode(value)
        case .object(let value):
            try container.encode(value)
        }
    }

    public var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    public var intValue: Int? {
        if case .int(let value) = self { return value }
        return nil
    }

    public var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    public var doubleValue: Double? {
        switch self {
        case .double(let value): value
        case .int(let value): Double(value)
        default: nil
        }
    }

    public var objectValue: [String: MCPJSONValue]? {
        if case .object(let value) = self { return value }
        return nil
    }

    public var arrayValue: [MCPJSONValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    public static func optionalString(_ value: String?) -> MCPJSONValue {
        value.map { .string($0) } ?? .null
    }

    public static func optionalDouble(_ value: Double?) -> MCPJSONValue {
        value.map { .double($0) } ?? .null
    }
}

public struct MCPRequest: Sendable, Hashable, Codable {
    public let jsonrpc: String
    public let id: MCPJSONValue?
    public let method: String
    public let params: [String: MCPJSONValue]?

    public init(
        jsonrpc: String = "2.0",
        id: MCPJSONValue? = nil,
        method: String,
        params: [String: MCPJSONValue]? = nil
    ) {
        self.jsonrpc = jsonrpc
        self.id = id
        self.method = method
        self.params = params
    }
}

public struct MCPErrorObject: Sendable, Hashable, Codable {
    public let code: Int
    public let message: String

    public init(code: Int, message: String) {
        self.code = code
        self.message = message
    }
}

public struct MCPResponse: Sendable, Hashable, Codable {
    public let jsonrpc: String
    public let id: MCPJSONValue?
    public let result: MCPJSONValue?
    public let error: MCPErrorObject?

    public init(id: MCPJSONValue?, result: MCPJSONValue) {
        self.jsonrpc = "2.0"
        self.id = id
        self.result = result
        self.error = nil
    }

    public init(id: MCPJSONValue?, error: MCPErrorObject) {
        self.jsonrpc = "2.0"
        self.id = id
        self.result = nil
        self.error = error
    }
}

public actor LocalMCPServer {
    public static let serverName = "gradlelens-local-mcp"
    public static let serverVersion = "0.1.0"
    public static let protocolVersion = "2024-11-05"

    public static let errorParseError = -32700
    public static let errorInvalidRequest = -32600
    public static let errorMethodNotFound = -32601
    public static let errorInvalidParams = -32602
    public static let errorDisabledOrRevoked = -32001
    public static let errorAccessDenied = -32003

    private static let disabledMessage = "Local MCP access is disabled or revoked."
    private static let deniedMessage = "Access denied: project is outside the approved MCP scope."

    private let historyStore: BuildHistoryStore
    private var policy: MCPAccessPolicy
    private let comparator = BuildComparator()

    public init(historyStore: BuildHistoryStore, policy: MCPAccessPolicy = .defaultOff) {
        self.historyStore = historyStore
        self.policy = policy
    }

    public func currentPolicy() -> MCPAccessPolicy {
        policy
    }

    public func updatePolicy(_ newPolicy: MCPAccessPolicy) {
        var updated = newPolicy
        if updated.tokenGeneration < policy.tokenGeneration {
            updated.tokenGeneration = policy.tokenGeneration
        }
        policy = updated
    }

    public func revokeAccess() {
        policy.revoke()
    }

    public func handleMessage(_ data: Data) async -> Data {
        let response: MCPResponse
        do {
            let request = try JSONDecoder().decode(MCPRequest.self, from: data)
            response = await handleRequest(request)
        } catch {
            response = MCPResponse(
                id: nil,
                error: MCPErrorObject(code: Self.errorParseError, message: "Invalid JSON-RPC request payload.")
            )
        }
        return encodeResponse(response)
    }

    public func handleRequest(_ request: MCPRequest) async -> MCPResponse {
        guard request.jsonrpc == "2.0", !request.method.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return MCPResponse(
                id: request.id,
                error: MCPErrorObject(code: Self.errorInvalidRequest, message: "Invalid JSON-RPC 2.0 request.")
            )
        }

        switch request.method {
        case "initialize":
            return handleInitialize(request)
        case "tools/list":
            return handleListTools(request)
        case "tools/call":
            return await handleCallTool(request)
        default:
            return MCPResponse(
                id: request.id,
                error: MCPErrorObject(code: Self.errorMethodNotFound, message: "Method not found: \(request.method)")
            )
        }
    }

    private func handleInitialize(_ request: MCPRequest) -> MCPResponse {
        if let authError = validateSession(in: request.params, arguments: nil, id: request.id) {
            return authError
        }

        let payload: MCPJSONValue = .object([
            "protocolVersion": .string(Self.protocolVersion),
            "serverInfo": .object([
                "name": .string(Self.serverName),
                "version": .string(Self.serverVersion),
            ]),
            "capabilities": .object([
                "tools": .object([:]),
            ]),
            "readOnly": .bool(policy.readOnly),
            "excludePrivateDiagnostics": .bool(policy.excludePrivateDiagnostics),
            "sessionGeneration": .int(policy.tokenGeneration),
            "allowedProjectCount": .int(policy.allowedProjectIDs.count),
        ])
        return MCPResponse(id: request.id, result: payload)
    }

    private func handleListTools(_ request: MCPRequest) -> MCPResponse {
        if let authError = validateSession(in: request.params, arguments: nil, id: request.id) {
            return authError
        }

        let readOnlyAnnotations: MCPJSONValue = .object([
            "readOnlyHint": .bool(true),
            "destructiveHint": .bool(false),
            "openWorldHint": .bool(false),
        ])

        let listRunsTool: MCPJSONValue = .object([
            "name": .string("list_runs"),
            "description": .string("List captured build runs for an explicitly allowed project. Read-only; excludes local report paths and private diagnostics."),
            "inputSchema": .object([
                "type": .string("object"),
                "required": .array([.string("project_id")]),
                "properties": .object([
                    "project_id": .object([
                        "type": .string("string"),
                        "description": .string("Exact identifier of an explicitly allowed project."),
                    ]),
                    "limit": .object([
                        "type": .string("integer"),
                        "minimum": .int(1),
                        "maximum": .int(100),
                        "description": .string("Maximum runs to return (1-100, default 20)."),
                    ]),
                    "outcome": .object([
                        "type": .string("string"),
                        "enum": .array([.string("succeeded"), .string("failed"), .string("unknown")]),
                        "description": .string("Optional build outcome filter."),
                    ]),
                    "session_generation": .object([
                        "type": .string("integer"),
                        "description": .string("Optional session token generation returned by initialize."),
                    ]),
                ]),
            ]),
            "annotations": readOnlyAnnotations,
        ])

        let compareBuildsTool: MCPJSONValue = .object([
            "name": .string("compare_builds"),
            "description": .string("Compare two captured builds within the same explicitly allowed project. Read-only; excludes local report paths and private diagnostics."),
            "inputSchema": .object([
                "type": .string("object"),
                "required": .array([
                    .string("project_id"),
                    .string("baseline_run_id"),
                    .string("candidate_run_id"),
                ]),
                "properties": .object([
                    "project_id": .object([
                        "type": .string("string"),
                        "description": .string("Exact identifier of an explicitly allowed project."),
                    ]),
                    "baseline_run_id": .object([
                        "type": .string("string"),
                        "description": .string("UUID of the baseline build run inside project_id."),
                    ]),
                    "candidate_run_id": .object([
                        "type": .string("string"),
                        "description": .string("UUID of the candidate build run inside project_id."),
                    ]),
                    "session_generation": .object([
                        "type": .string("integer"),
                        "description": .string("Optional session token generation returned by initialize."),
                    ]),
                ]),
            ]),
            "annotations": readOnlyAnnotations,
        ])

        let queryTestsTool: MCPJSONValue = .object([
            "name": .string("query_test_outcomes"),
            "description": .string("Query structured test attempt metadata for an explicitly allowed project or run. Excludes assertions, stack traces, console output, local paths, and private diagnostics."),
            "inputSchema": .object([
                "type": .string("object"),
                "required": .array([.string("project_id")]),
                "properties": .object([
                    "project_id": .object([
                        "type": .string("string"),
                        "description": .string("Exact identifier of an explicitly allowed project."),
                    ]),
                    "run_id": .object([
                        "type": .string("string"),
                        "description": .string("Optional UUID of a specific run inside project_id."),
                    ]),
                    "outcome": .object([
                        "type": .string("string"),
                        "enum": .array([.string("passed"), .string("failed"), .string("skipped"), .string("unknown")]),
                        "description": .string("Optional test attempt outcome filter."),
                    ]),
                    "limit": .object([
                        "type": .string("integer"),
                        "minimum": .int(1),
                        "maximum": .int(200),
                        "description": .string("Maximum test attempts to return (1-200, default 100)."),
                    ]),
                    "session_generation": .object([
                        "type": .string("integer"),
                        "description": .string("Optional session token generation returned by initialize."),
                    ]),
                ]),
            ]),
            "annotations": readOnlyAnnotations,
        ])

        return MCPResponse(
            id: request.id,
            result: .object(["tools": .array([listRunsTool, compareBuildsTool, queryTestsTool])])
        )
    }

    private func handleCallTool(_ request: MCPRequest) async -> MCPResponse {
        let params = request.params ?? [:]
        let arguments = params["arguments"]?.objectValue

        if let authError = validateSession(in: params, arguments: arguments, id: request.id) {
            return authError
        }

        guard let toolName = params["name"]?.stringValue, !toolName.isEmpty else {
            return MCPResponse(
                id: request.id,
                error: MCPErrorObject(code: Self.errorInvalidParams, message: "Missing required parameter: name.")
            )
        }

        let toolArgs = arguments ?? [:]

        switch toolName {
        case "list_runs":
            return await handleListRuns(id: request.id, args: toolArgs)
        case "compare_builds":
            return await handleCompareBuilds(id: request.id, args: toolArgs)
        case "query_test_outcomes":
            return await handleQueryTestOutcomes(id: request.id, args: toolArgs)
        default:
            return MCPResponse(
                id: request.id,
                error: MCPErrorObject(code: Self.errorMethodNotFound, message: "Tool not found: \(toolName)")
            )
        }
    }

    private func handleListRuns(id: MCPJSONValue?, args: [String: MCPJSONValue]) async -> MCPResponse {
        guard let projectID = args["project_id"]?.stringValue else {
            return invalidParams(id: id, message: "Missing required parameter: project_id.")
        }
        guard policy.isAuthorized(projectID: projectID) else {
            return accessDenied(id: id)
        }

        let limit: Int
        if let rawLimit = args["limit"] {
            guard let parsed = rawLimit.intValue else {
                return invalidParams(id: id, message: "Parameter limit must be an integer.")
            }
            limit = min(max(parsed, 1), 100)
        } else {
            limit = 20
        }

        let outcomeFilter: BuildOutcome?
        if let rawOutcome = args["outcome"] {
            guard let text = rawOutcome.stringValue, let parsed = BuildOutcome(rawValue: text) else {
                return invalidParams(id: id, message: "Parameter outcome must be one of: succeeded, failed, unknown.")
            }
            outcomeFilter = parsed
        } else {
            outcomeFilter = nil
        }

        do {
            let runs = try await historyStore.builds(
                forProjectID: projectID,
                matching: BuildQuery(outcome: outcomeFilter, limit: limit)
            )
            let formattedRuns: [MCPJSONValue] = runs.map { record in
                .object([
                    "run_id": .string(record.id.uuidString),
                    "started_at": .string(Self.formatISO8601(record.startedAt)),
                    "duration_seconds": .double(record.duration),
                    "outcome": .string(record.outcome.rawValue),
                    "requested_tasks": .array(record.requestedTasks.map { .string($0) }),
                    "gradle_version": .optionalString(record.gradleVersion),
                    "git_branch": .optionalString(record.gitBranch),
                    "git_commit": .optionalString(record.gitCommit),
                    "timing_basis": .string(record.context.basis.rawValue),
                    "partial": .bool(record.context.partial),
                    "failed_tasks": .array(record.context.failedTasks.map { .string($0) }),
                ])
            }

            let structured: MCPJSONValue = .object([
                "project_id": .string(projectID),
                "read_only": .bool(true),
                "count": .int(formattedRuns.count),
                "runs": .array(formattedRuns),
            ])
            return toolSuccess(id: id, structured: structured)
        } catch {
            return MCPResponse(
                id: id,
                error: MCPErrorObject(code: -32603, message: "Unable to read build history for the allowed project.")
            )
        }
    }

    private func handleCompareBuilds(id: MCPJSONValue?, args: [String: MCPJSONValue]) async -> MCPResponse {
        guard let projectID = args["project_id"]?.stringValue else {
            return invalidParams(id: id, message: "Missing required parameter: project_id.")
        }
        guard policy.isAuthorized(projectID: projectID) else {
            return accessDenied(id: id)
        }

        guard let baselineIDText = args["baseline_run_id"]?.stringValue,
              let baselineID = UUID(uuidString: baselineIDText)
        else {
            return invalidParams(id: id, message: "Parameter baseline_run_id must be a valid UUID.")
        }

        guard let candidateIDText = args["candidate_run_id"]?.stringValue,
              let candidateID = UUID(uuidString: candidateIDText)
        else {
            return invalidParams(id: id, message: "Parameter candidate_run_id must be a valid UUID.")
        }

        do {
            // Return identical access-denied responses for missing or cross-project IDs
            // so callers cannot probe whether a run UUID exists in another project.
            guard let baselineRecord = try await historyStore.build(id: baselineID),
                  let candidateRecord = try await historyStore.build(id: candidateID),
                  baselineRecord.projectID == projectID,
                  candidateRecord.projectID == projectID
            else {
                return accessDenied(id: id)
            }

            let baselineDetail = try await historyStore.detail(for: baselineRecord)
            let candidateDetail = try await historyStore.detail(for: candidateRecord)
            let comparison = comparator.compare(baseline: baselineDetail, candidate: candidateDetail)

            let phaseDeltas: [MCPJSONValue] = comparison.phaseDeltas.map { phase in
                .object([
                    "name": .string(phase.name),
                    "baseline_seconds": .double(phase.baseline),
                    "candidate_seconds": .double(phase.candidate),
                    "delta_seconds": .double(phase.delta),
                ])
            }

            let cacheFlips: [MCPJSONValue] = comparison.cacheFlips.map { delta in
                Self.encodeTaskDelta(delta)
            }
            let reuseLosses = comparison.cacheFlips.filter { $0.reuseExplanation?.isReuseLoss == true }.count

            let taskDeltas: [MCPJSONValue] = comparison.sharedTaskDeltas.prefix(50).map { delta in
                Self.encodeTaskDelta(delta)
            }

            let appeared: [MCPJSONValue] = comparison.appeared.prefix(50).map { task in
                .object([
                    "path": .string(task.path),
                    "result": .string(task.result.rawValue),
                    "duration_seconds": .double(task.duration),
                ])
            }

            let disappeared: [MCPJSONValue] = comparison.disappeared.prefix(50).map { task in
                .object([
                    "path": .string(task.path),
                    "result": .string(task.result.rawValue),
                    "duration_seconds": .double(task.duration),
                ])
            }

            let structured: MCPJSONValue = .object([
                "project_id": .string(projectID),
                "read_only": .bool(true),
                "baseline_run_id": .string(baselineRecord.id.uuidString),
                "candidate_run_id": .string(candidateRecord.id.uuidString),
                "baseline_duration_seconds": .double(baselineRecord.duration),
                "candidate_duration_seconds": .double(candidateRecord.duration),
                "duration_delta_seconds": .double(comparison.durationDelta),
                "can_compare_duration": .bool(comparison.canCompareDuration),
                "has_task_evidence": .bool(comparison.hasTaskEvidence),
                "phase_deltas": .array(phaseDeltas),
                "cache_flip_count": .int(comparison.cacheFlips.count),
                "reuse_losses": .int(reuseLosses),
                "cache_flips": .array(cacheFlips),
                "task_deltas": .array(taskDeltas),
                "appeared_tasks": .array(appeared),
                "disappeared_tasks": .array(disappeared),
            ])
            return toolSuccess(id: id, structured: structured)
        } catch {
            return MCPResponse(
                id: id,
                error: MCPErrorObject(code: -32603, message: "Unable to compare builds for the allowed project.")
            )
        }
    }

    private func handleQueryTestOutcomes(id: MCPJSONValue?, args: [String: MCPJSONValue]) async -> MCPResponse {
        guard let projectID = args["project_id"]?.stringValue else {
            return invalidParams(id: id, message: "Missing required parameter: project_id.")
        }
        guard policy.isAuthorized(projectID: projectID) else {
            return accessDenied(id: id)
        }

        let requestedRunID: UUID?
        if let rawRunID = args["run_id"] {
            guard let text = rawRunID.stringValue, let parsed = UUID(uuidString: text) else {
                return invalidParams(id: id, message: "Parameter run_id must be a valid UUID.")
            }
            requestedRunID = parsed
        } else {
            requestedRunID = nil
        }

        let outcomeFilter: TestAttemptOutcome?
        if let rawOutcome = args["outcome"] {
            guard let text = rawOutcome.stringValue, let parsed = TestAttemptOutcome(rawValue: text) else {
                return invalidParams(id: id, message: "Parameter outcome must be one of: passed, failed, skipped, unknown.")
            }
            outcomeFilter = parsed
        } else {
            outcomeFilter = nil
        }

        let limit: Int
        if let rawLimit = args["limit"] {
            guard let parsed = rawLimit.intValue else {
                return invalidParams(id: id, message: "Parameter limit must be an integer.")
            }
            limit = min(max(parsed, 1), 200)
        } else {
            limit = 100
        }

        do {
            let records: [BuildRecord]
            if let requestedRunID {
                guard let record = try await historyStore.build(id: requestedRunID),
                      record.projectID == projectID
                else {
                    return accessDenied(id: id)
                }
                records = [record]
            } else {
                records = try await historyStore.builds(
                    forProjectID: projectID,
                    matching: BuildQuery(limit: 50)
                )
            }

            var outcomes: [MCPJSONValue] = []
            var truncated = false
            for record in records {
                let detail = try await historyStore.detail(for: record)
                guard let attempts = detail.report?.testExecutions else { continue }
                for attempt in attempts {
                    if let outcomeFilter, attempt.outcome != outcomeFilter {
                        continue
                    }
                    if outcomes.count >= limit {
                        truncated = true
                        break
                    }
                    outcomes.append(
                        .object([
                            "run_id": .string(record.id.uuidString),
                            "case_key": .string(attempt.caseKey),
                            "task_path": .string(attempt.taskPath),
                            "suite_name": .string(attempt.suiteName),
                            "class_name": .string(attempt.className),
                            "test_name": .string(attempt.testName),
                            "attempt": .int(attempt.attempt),
                            "outcome": .string(attempt.outcome.rawValue),
                            "retry_evidence": .string(attempt.retryEvidence.rawValue),
                            "duration_seconds": .double(attempt.duration),
                            "failure_count": .int(attempt.failureCount),
                        ])
                    )
                }
                if truncated { break }
            }

            let structured: MCPJSONValue = .object([
                "project_id": .string(projectID),
                "run_id": .optionalString(requestedRunID?.uuidString),
                "read_only": .bool(true),
                "count": .int(outcomes.count),
                "truncated": .bool(truncated),
                "outcomes": .array(outcomes),
            ])
            return toolSuccess(id: id, structured: structured)
        } catch {
            return MCPResponse(
                id: id,
                error: MCPErrorObject(code: -32603, message: "Unable to query test outcomes for the allowed project.")
            )
        }
    }

    private func validateSession(
        in params: [String: MCPJSONValue]?,
        arguments: [String: MCPJSONValue]?,
        id: MCPJSONValue?
    ) -> MCPResponse? {
        guard policy.isAuthorized() else {
            return MCPResponse(
                id: id,
                error: MCPErrorObject(code: Self.errorDisabledOrRevoked, message: Self.disabledMessage)
            )
        }

        if let rawGen = params?["session_generation"] {
            guard let supplied = rawGen.intValue else {
                return invalidParams(id: id, message: "Parameter session_generation must be an integer.")
            }
            guard policy.isAuthorized(sessionGeneration: supplied) else {
                return MCPResponse(
                    id: id,
                    error: MCPErrorObject(code: Self.errorDisabledOrRevoked, message: Self.disabledMessage)
                )
            }
        }

        if let rawGen = arguments?["session_generation"] {
            guard let supplied = rawGen.intValue else {
                return invalidParams(id: id, message: "Parameter session_generation must be an integer.")
            }
            guard policy.isAuthorized(sessionGeneration: supplied) else {
                return MCPResponse(
                    id: id,
                    error: MCPErrorObject(code: Self.errorDisabledOrRevoked, message: Self.disabledMessage)
                )
            }
        }

        return nil
    }

    private func accessDenied(id: MCPJSONValue?) -> MCPResponse {
        MCPResponse(
            id: id,
            error: MCPErrorObject(code: Self.errorAccessDenied, message: Self.deniedMessage)
        )
    }

    private func invalidParams(id: MCPJSONValue?, message: String) -> MCPResponse {
        MCPResponse(
            id: id,
            error: MCPErrorObject(code: Self.errorInvalidParams, message: message)
        )
    }

    private func toolSuccess(id: MCPJSONValue?, structured: MCPJSONValue) -> MCPResponse {
        let text = encodeJSONString(structured)
        return MCPResponse(
            id: id,
            result: .object([
                "content": .array([
                    .object([
                        "type": .string("text"),
                        "text": .string(text),
                    ]),
                ]),
                "structuredContent": structured,
                "isError": .bool(false),
            ])
        )
    }

    private func encodeResponse(_ response: MCPResponse) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(response)) ?? Data(#"{"jsonrpc":"2.0","error":{"code":-32603,"message":"Encoding failed."}}"#.utf8)
    }

    private func encodeJSONString(_ value: MCPJSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    private static func encodeTaskDelta(_ delta: TaskDelta) -> MCPJSONValue {
        .object([
            "path": .string(delta.path),
            "baseline_result": .optionalString(delta.baselineResult?.rawValue),
            "candidate_result": .optionalString(delta.candidateResult?.rawValue),
            "baseline_duration_seconds": .optionalDouble(delta.baselineDuration),
            "candidate_duration_seconds": .optionalDouble(delta.candidateDuration),
            "duration_delta_seconds": .optionalDouble(delta.durationDelta),
            "cache_flipped": .bool(delta.cacheFlipped),
            "reasons": .array(delta.reasons.map { .string($0) }),
            "changed_inputs": .array(delta.changedInputs.map { .string($0) }),
        ])
    }

    private static func formatISO8601(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }
}
