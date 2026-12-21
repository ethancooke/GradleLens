import Foundation
import Testing
@testable import GradleLensCore

@Suite("Local read-only MCP")
struct LocalMCPTests {
    private struct SeededFixture {
        let store: BuildHistoryStore
        let diagnosticsStore: PrivateDiagnosticsStore
        let projectA: String
        let projectB: String
        let alphaBaselineID: UUID
        let alphaCandidateID: UUID
        let betaRunID: UUID
    }

    private func makeFixture() async throws -> SeededFixture {
        let store = try BuildHistoryStore.inMemory()
        let diagnosticsStore = try PrivateDiagnosticsStore.inMemory()

        let projectA = "/Users/dev/alpha"
        let projectB = "/Users/dev/beta"

        try await store.upsertProject(
            GradleProject(rootPath: projectA, name: "Alpha", lastOpenedAt: Date(timeIntervalSince1970: 1_700_000_000), source: .manual)
        )
        try await store.upsertProject(
            GradleProject(rootPath: projectB, name: "Beta", lastOpenedAt: Date(timeIntervalSince1970: 1_700_000_100), source: .manual)
        )

        let alphaBaselineID = UUID()
        let alphaCandidateID = UUID()
        let betaRunID = UUID()

        var alphaContext = RunContext(basis: .client)
        alphaContext.failure = "RAW_FAILURE_SENTINEL"

        let baselineRecord = BuildRecord(
            id: alphaBaselineID,
            projectID: projectA,
            startedAt: Date(timeIntervalSince1970: 1_700_000_200),
            duration: 12.5,
            outcome: .succeeded,
            requestedTasks: [":app:test"],
            gradleVersion: "8.10",
            profilePath: "/Users/dev/alpha/build/reports/profile/secret-baseline.html",
            scanPath: "/Users/dev/alpha/.gradle/gradlelens/runs/secret-baseline.json",
            gitBranch: "main",
            gitCommit: "abc1234",
            context: RunContext(basis: .client)
        )
        let baselineReport = ProfileReport(
            sourcePath: "/Users/dev/alpha/.gradle/gradlelens/runs/secret-baseline.json",
            startedAt: baselineRecord.startedAt,
            requestedTasks: [":app:test"],
            summary: ProfileSummary(
                totalBuildTime: 12.5,
                startup: 0.5,
                settingsAndBuildSrc: 0.4,
                loadingProjects: 0.3,
                configuringProjects: 1.0,
                artifactTransforms: 0.1,
                taskExecution: 10.2
            ),
            configuration: [],
            dependencyResolution: [],
            artifactTransforms: [],
            projectTotals: [],
            tasks: [
                ProfileTask(path: ":app:compileKotlin", duration: 0.4, result: .fromCache),
                ProfileTask(path: ":app:test", duration: 9.8, result: .executed),
            ],
            declaredOutcome: .succeeded,
            testExecutions: [
                TestAttemptRecord(
                    taskPath: ":app:test",
                    suiteName: "AuthSuite",
                    className: "com.example.AuthTest",
                    testName: "rejectsExpiredToken",
                    attempt: 1,
                    outcome: .passed,
                    duration: 0.12,
                    startOffset: 1.0,
                    failureCount: 0
                ),
            ]
        )

        let candidateRecord = BuildRecord(
            id: alphaCandidateID,
            projectID: projectA,
            startedAt: Date(timeIntervalSince1970: 1_700_000_500),
            duration: 18.0,
            outcome: .succeeded,
            requestedTasks: [":app:test"],
            gradleVersion: "8.10",
            profilePath: "/Users/dev/alpha/build/reports/profile/secret-candidate.html",
            scanPath: "/Users/dev/alpha/.gradle/gradlelens/runs/secret-candidate.json",
            gitBranch: "main",
            gitCommit: "def5678",
            context: alphaContext
        )
        let candidateReport = ProfileReport(
            sourcePath: "/Users/dev/alpha/.gradle/gradlelens/runs/secret-candidate.json",
            startedAt: candidateRecord.startedAt,
            requestedTasks: [":app:test"],
            summary: ProfileSummary(
                totalBuildTime: 18.0,
                startup: 0.5,
                settingsAndBuildSrc: 0.4,
                loadingProjects: 0.3,
                configuringProjects: 1.2,
                artifactTransforms: 0.1,
                taskExecution: 15.5
            ),
            configuration: [],
            dependencyResolution: [],
            artifactTransforms: [],
            projectTotals: [],
            tasks: [
                ProfileTask(
                    path: ":app:compileKotlin",
                    duration: 4.2,
                    result: .executed,
                    reasons: ["Input property 'sources' has changed"],
                    changedInputs: ["sources"]
                ),
                ProfileTask(path: ":app:test", duration: 11.3, result: .executed),
            ],
            declaredOutcome: .succeeded,
            testExecutions: [
                TestAttemptRecord(
                    taskPath: ":app:test",
                    suiteName: "AuthSuite",
                    className: "com.example.AuthTest",
                    testName: "rejectsExpiredToken",
                    attempt: 1,
                    outcome: .failed,
                    duration: 0.45,
                    startOffset: 4.3,
                    failureCount: 1
                ),
                TestAttemptRecord(
                    taskPath: ":app:test",
                    suiteName: "AuthSuite",
                    className: "com.example.AuthTest",
                    testName: "rejectsExpiredToken",
                    attempt: 2,
                    outcome: .passed,
                    duration: 0.21,
                    startOffset: 4.8,
                    failureCount: 0
                ),
                TestAttemptRecord(
                    taskPath: ":app:test",
                    suiteName: "AuthSuite",
                    className: "com.example.AuthTest",
                    testName: "skipsDisabledFlow",
                    attempt: 1,
                    outcome: .skipped,
                    duration: 0.01,
                    startOffset: 5.1,
                    failureCount: 0
                ),
            ]
        )

        let betaRecord = BuildRecord(
            id: betaRunID,
            projectID: projectB,
            startedAt: Date(timeIntervalSince1970: 1_700_000_600),
            duration: 9.0,
            outcome: .failed,
            requestedTasks: [":beta:secretTask"],
            gradleVersion: "8.10",
            profilePath: "/Users/dev/beta/build/reports/profile/beta-secret.html",
            scanPath: "/Users/dev/beta/.gradle/gradlelens/runs/beta-secret.json",
            gitBranch: "secret-branch",
            gitCommit: "999aaaa",
            context: RunContext(basis: .client)
        )
        let betaReport = ProfileReport(
            sourcePath: "/Users/dev/beta/.gradle/gradlelens/runs/beta-secret.json",
            startedAt: betaRecord.startedAt,
            requestedTasks: [":beta:secretTask"],
            summary: ProfileSummary(
                totalBuildTime: 9.0,
                startup: 0.5,
                settingsAndBuildSrc: 0.2,
                loadingProjects: 0.2,
                configuringProjects: 0.6,
                artifactTransforms: 0.0,
                taskExecution: 7.5
            ),
            configuration: [],
            dependencyResolution: [],
            artifactTransforms: [],
            projectTotals: [],
            tasks: [
                ProfileTask(path: ":beta:BETA_SECRET_TASK", duration: 7.5, result: .failed),
            ],
            declaredOutcome: .failed,
            testExecutions: [
                TestAttemptRecord(
                    taskPath: ":beta:test",
                    suiteName: "BetaSuite",
                    className: "com.beta.SecretTest",
                    testName: "BETA_SECRET_TEST",
                    attempt: 1,
                    outcome: .failed,
                    duration: 0.9,
                    failureCount: 1
                ),
            ]
        )

        try await store.save(BuildDetail(record: baselineRecord, report: baselineReport), stamp: "s1")
        try await store.save(BuildDetail(record: candidateRecord, report: candidateReport), stamp: "s2")
        try await store.save(BuildDetail(record: betaRecord, report: betaReport), stamp: "s3")

        let diagPolicy = PrivateDiagnosticsPolicy(
            captureConsoleOutput: true,
            captureAssertions: true,
            captureStackTraces: true,
            retentionDays: 7,
            searchableLineLinksEnabled: true
        )
        _ = try await diagnosticsStore.ingest(
            rawText: "ASSERTION_SECRET_BODY expected true got false",
            kind: .assertion,
            runID: alphaCandidateID,
            projectID: projectA,
            policy: diagPolicy
        )
        _ = try await diagnosticsStore.ingest(
            rawText: "STACK_TRACE_SECRET_FRAME at com.example.AuthTest.rejectsExpiredToken(AuthTest.kt:42)",
            kind: .stackTrace,
            runID: alphaCandidateID,
            projectID: projectA,
            policy: diagPolicy
        )
        _ = try await diagnosticsStore.ingest(
            rawText: "CONSOLE_SECRET_OUTPUT downloading internal artifact",
            kind: .consoleOutput,
            runID: alphaCandidateID,
            projectID: projectA,
            policy: diagPolicy
        )

        return SeededFixture(
            store: store,
            diagnosticsStore: diagnosticsStore,
            projectA: projectA,
            projectB: projectB,
            alphaBaselineID: alphaBaselineID,
            alphaCandidateID: alphaCandidateID,
            betaRunID: betaRunID
        )
    }

    private func send(_ server: LocalMCPServer, _ request: MCPRequest) async throws -> (MCPResponse, String) {
        let data = try JSONEncoder().encode(request)
        let responseData = await server.handleMessage(data)
        let response = try JSONDecoder().decode(MCPResponse.self, from: responseData)
        return (response, String(decoding: responseData, as: UTF8.self))
    }

    @Test("Default-off policy rejects initialize, tools/list, and tools/call with -32001")
    func defaultOffRejectsAllMethods() async throws {
        let fixture = try await makeFixture()
        let policy = MCPAccessPolicy.defaultOff
        #expect(policy.enabled == false)
        #expect(policy.allowedProjectIDs.isEmpty)
        #expect(policy.readOnly == true)
        #expect(policy.excludePrivateDiagnostics == true)
        #expect(policy.clientDisclosure.allowedProjectCount == 0)

        let server = LocalMCPServer(historyStore: fixture.store, policy: policy)

        let (initRes, _) = try await send(server, MCPRequest(id: .int(1), method: "initialize"))
        #expect(initRes.error?.code == LocalMCPServer.errorDisabledOrRevoked)

        let (listRes, _) = try await send(server, MCPRequest(id: .int(2), method: "tools/list"))
        #expect(listRes.error?.code == LocalMCPServer.errorDisabledOrRevoked)

        for (idx, tool) in ["list_runs", "compare_builds", "query_test_outcomes"].enumerated() {
            let (callRes, _) = try await send(
                server,
                MCPRequest(
                    id: .int(10 + idx),
                    method: "tools/call",
                    params: [
                        "name": .string(tool),
                        "arguments": .object(["project_id": .string(fixture.projectA)]),
                    ]
                )
            )
            #expect(callRes.error?.code == LocalMCPServer.errorDisabledOrRevoked)
        }
    }

    @Test("Explicit project scope allows Project A and denies Project B and cross-project run IDs")
    func explicitProjectScopeDeniesUnselectedAndCrossProjectIDs() async throws {
        let fixture = try await makeFixture()
        let policy = MCPAccessPolicy(enabled: true, allowedProjectIDs: [fixture.projectA])
        let server = LocalMCPServer(historyStore: fixture.store, policy: policy)

        // Allowed: Project A list_runs
        let (alphaRuns, _) = try await send(
            server,
            MCPRequest(
                id: .int(1),
                method: "tools/call",
                params: [
                    "name": .string("list_runs"),
                    "arguments": .object(["project_id": .string(fixture.projectA)]),
                ]
            )
        )
        #expect(alphaRuns.error == nil)
        let alphaCount = alphaRuns.result?.objectValue?["structuredContent"]?.objectValue?["count"]?.intValue
        #expect(alphaCount == 2)

        // Denied: Project B list_runs, compare_builds, query_test_outcomes
        let deniedCalls: [MCPRequest] = [
            MCPRequest(
                id: .int(2),
                method: "tools/call",
                params: [
                    "name": .string("list_runs"),
                    "arguments": .object(["project_id": .string(fixture.projectB)]),
                ]
            ),
            MCPRequest(
                id: .int(3),
                method: "tools/call",
                params: [
                    "name": .string("compare_builds"),
                    "arguments": .object([
                        "project_id": .string(fixture.projectB),
                        "baseline_run_id": .string(fixture.betaRunID.uuidString),
                        "candidate_run_id": .string(fixture.betaRunID.uuidString),
                    ]),
                ]
            ),
            MCPRequest(
                id: .int(4),
                method: "tools/call",
                params: [
                    "name": .string("query_test_outcomes"),
                    "arguments": .object(["project_id": .string(fixture.projectB)]),
                ]
            ),
            // Cross-project probing via compare_builds under allowed Project A
            MCPRequest(
                id: .int(5),
                method: "tools/call",
                params: [
                    "name": .string("compare_builds"),
                    "arguments": .object([
                        "project_id": .string(fixture.projectA),
                        "baseline_run_id": .string(fixture.alphaBaselineID.uuidString),
                        "candidate_run_id": .string(fixture.betaRunID.uuidString),
                    ]),
                ]
            ),
            // Cross-project probing via query_test_outcomes under allowed Project A
            MCPRequest(
                id: .int(6),
                method: "tools/call",
                params: [
                    "name": .string("query_test_outcomes"),
                    "arguments": .object([
                        "project_id": .string(fixture.projectA),
                        "run_id": .string(fixture.betaRunID.uuidString),
                    ]),
                ]
            ),
        ]

        for request in deniedCalls {
            let (response, raw) = try await send(server, request)
            #expect(response.error?.code == LocalMCPServer.errorAccessDenied)
            #expect(response.result == nil)
            #expect(!raw.contains("BETA_SECRET"))
            #expect(!raw.contains("secret-branch"))
            #expect(!raw.contains(fixture.betaRunID.uuidString))
        }
    }

    @Test("compare_builds returns duration delta and reuse/task deltas for allowed project")
    func compareBuildsReturnsDurationAndReuseDeltas() async throws {
        let fixture = try await makeFixture()
        let server = LocalMCPServer(
            historyStore: fixture.store,
            policy: MCPAccessPolicy(enabled: true, allowedProjectIDs: [fixture.projectA])
        )

        let (response, raw) = try await send(
            server,
            MCPRequest(
                id: .int(1),
                method: "tools/call",
                params: [
                    "name": .string("compare_builds"),
                    "arguments": .object([
                        "project_id": .string(fixture.projectA),
                        "baseline_run_id": .string(fixture.alphaBaselineID.uuidString),
                        "candidate_run_id": .string(fixture.alphaCandidateID.uuidString),
                    ]),
                ]
            )
        )
        #expect(response.error == nil)

        let content = response.result?.objectValue?["structuredContent"]?.objectValue
        #expect(content?["duration_delta_seconds"]?.doubleValue == 5.5)
        #expect(content?["can_compare_duration"]?.boolValue == true)
        #expect(content?["has_task_evidence"]?.boolValue == true)
        #expect(content?["cache_flip_count"]?.intValue == 1)
        #expect(content?["reuse_losses"]?.intValue == 1)

        let flip = content?["cache_flips"]?.arrayValue?.first?.objectValue
        #expect(flip?["path"]?.stringValue == ":app:compileKotlin")
        #expect(flip?["baseline_result"]?.stringValue == "fromCache")
        #expect(flip?["candidate_result"]?.stringValue == "executed")
        let flipDelta = try #require(flip?["duration_delta_seconds"]?.doubleValue)
        #expect(abs(flipDelta - 3.8) < 0.0001)
        #expect(flip?["changed_inputs"]?.arrayValue == [.string("sources")])

        #expect(!raw.contains("secret-baseline.html"))
        #expect(!raw.contains("secret-candidate.json"))
        #expect(!raw.contains("RAW_FAILURE_SENTINEL"))
    }

    @Test("query_test_outcomes excludes private diagnostics, assertions, stack traces, and local paths")
    func queryTestOutcomesExcludesPrivateData() async throws {
        let fixture = try await makeFixture()
        let storedDiagnostics = try await fixture.diagnosticsStore.entries(forRunID: fixture.alphaCandidateID)
        #expect(storedDiagnostics.count == 3)

        let server = LocalMCPServer(
            historyStore: fixture.store,
            policy: MCPAccessPolicy(enabled: true, allowedProjectIDs: [fixture.projectA])
        )

        let (listRes, listRaw) = try await send(
            server,
            MCPRequest(
                id: .int(1),
                method: "tools/call",
                params: [
                    "name": .string("list_runs"),
                    "arguments": .object(["project_id": .string(fixture.projectA)]),
                ]
            )
        )
        #expect(listRes.error == nil)

        let (testRes, testRaw) = try await send(
            server,
            MCPRequest(
                id: .int(2),
                method: "tools/call",
                params: [
                    "name": .string("query_test_outcomes"),
                    "arguments": .object([
                        "project_id": .string(fixture.projectA),
                        "run_id": .string(fixture.alphaCandidateID.uuidString),
                    ]),
                ]
            )
        )
        #expect(testRes.error == nil)

        let content = testRes.result?.objectValue?["structuredContent"]?.objectValue
        let outcomes = content?["outcomes"]?.arrayValue ?? []
        #expect(outcomes.count == 3)

        let first = outcomes.first?.objectValue
        #expect(first?["case_key"]?.stringValue == ":app:test#AuthSuite#com.example.AuthTest#rejectsExpiredToken")
        #expect(first?["task_path"]?.stringValue == ":app:test")
        #expect(first?["suite_name"]?.stringValue == "AuthSuite")
        #expect(first?["class_name"]?.stringValue == "com.example.AuthTest")
        #expect(first?["test_name"]?.stringValue == "rejectsExpiredToken")
        #expect(first?["attempt"]?.intValue == 1)
        #expect(first?["outcome"]?.stringValue == "failed")
        #expect(first?["retry_evidence"]?.stringValue == "none")
        #expect(first?["duration_seconds"]?.doubleValue == 0.45)
        #expect(first?["failure_count"]?.intValue == 1)

        // Outcome filter works
        let (failedOnlyRes, _) = try await send(
            server,
            MCPRequest(
                id: .int(3),
                method: "tools/call",
                params: [
                    "name": .string("query_test_outcomes"),
                    "arguments": .object([
                        "project_id": .string(fixture.projectA),
                        "outcome": .string("failed"),
                    ]),
                ]
            )
        )
        let failedOutcomes = failedOnlyRes.result?.objectValue?["structuredContent"]?.objectValue?["outcomes"]?.arrayValue ?? []
        #expect(failedOutcomes.count == 1)

        let forbidden = [
            "ASSERTION_SECRET_BODY",
            "STACK_TRACE_SECRET_FRAME",
            "CONSOLE_SECRET_OUTPUT",
            "RAW_FAILURE_SENTINEL",
            "secret-baseline.html",
            "secret-candidate.html",
            "secret-baseline.json",
            "secret-candidate.json",
            "profile_path",
            "scan_path",
            "source_path",
            "BETA_SECRET",
        ]
        for secret in forbidden {
            #expect(!listRaw.contains(secret))
            #expect(!testRaw.contains(secret))
        }
    }

    @Test("Revocation immediately invalidates access and prior session generations")
    func instantRevocationInvalidatesSessions() async throws {
        let fixture = try await makeFixture()
        let server = LocalMCPServer(
            historyStore: fixture.store,
            policy: MCPAccessPolicy(enabled: true, allowedProjectIDs: [fixture.projectA])
        )

        let (initRes, _) = try await send(server, MCPRequest(id: .int(1), method: "initialize"))
        #expect(initRes.error == nil)
        let generation = try #require(initRes.result?.objectValue?["sessionGeneration"]?.intValue)
        #expect(generation == 1)

        let (beforeRevoke, _) = try await send(
            server,
            MCPRequest(
                id: .int(2),
                method: "tools/call",
                params: [
                    "name": .string("list_runs"),
                    "session_generation": .int(generation),
                    "arguments": .object(["project_id": .string(fixture.projectA)]),
                ]
            )
        )
        #expect(beforeRevoke.error == nil)

        await server.revokeAccess()
        let revokedPolicy = await server.currentPolicy()
        #expect(revokedPolicy.enabled == false)
        #expect(revokedPolicy.revoked == true)
        #expect(revokedPolicy.allowedProjectIDs.isEmpty)
        #expect(revokedPolicy.tokenGeneration == generation + 1)

        let (afterRevokeWithGen, _) = try await send(
            server,
            MCPRequest(
                id: .int(3),
                method: "tools/call",
                params: [
                    "name": .string("list_runs"),
                    "session_generation": .int(generation),
                    "arguments": .object(["project_id": .string(fixture.projectA)]),
                ]
            )
        )
        #expect(afterRevokeWithGen.error?.code == LocalMCPServer.errorDisabledOrRevoked)

        let (afterRevokeNoGen, _) = try await send(
            server,
            MCPRequest(
                id: .int(4),
                method: "tools/call",
                params: [
                    "name": .string("list_runs"),
                    "arguments": .object(["project_id": .string(fixture.projectA)]),
                ]
            )
        )
        #expect(afterRevokeNoGen.error?.code == LocalMCPServer.errorDisabledOrRevoked)

        // Even after explicitly re-enabling, the old session generation stays rejected.
        await server.updatePolicy(MCPAccessPolicy(enabled: true, allowedProjectIDs: [fixture.projectA], revoked: false, tokenGeneration: 1))
        let (staleSessionRes, _) = try await send(
            server,
            MCPRequest(
                id: .int(5),
                method: "tools/call",
                params: [
                    "name": .string("list_runs"),
                    "session_generation": .int(generation),
                    "arguments": .object(["project_id": .string(fixture.projectA)]),
                ]
            )
        )
        #expect(staleSessionRes.error?.code == LocalMCPServer.errorDisabledOrRevoked)
    }

    @Test("Unknown and mutating tools or methods are rejected with -32601")
    func unknownAndMutatingToolsRejected() async throws {
        let fixture = try await makeFixture()
        let server = LocalMCPServer(
            historyStore: fixture.store,
            policy: MCPAccessPolicy(enabled: true, allowedProjectIDs: [fixture.projectA])
        )

        let (toolsRes, _) = try await send(server, MCPRequest(id: .int(1), method: "tools/list"))
        let toolNames = toolsRes.result?.objectValue?["tools"]?.arrayValue?
            .compactMap { $0.objectValue?["name"]?.stringValue } ?? []
        #expect(Set(toolNames) == ["list_runs", "compare_builds", "query_test_outcomes"])

        for (index, name) in ["run_gradle", "delete_run", "write_file", "get_private_diagnostics", "unknown_tool"].enumerated() {
            let (response, _) = try await send(
                server,
                MCPRequest(
                    id: .int(10 + index),
                    method: "tools/call",
                    params: [
                        "name": .string(name),
                        "arguments": .object(["project_id": .string(fixture.projectA)]),
                    ]
                )
            )
            #expect(response.error?.code == LocalMCPServer.errorMethodNotFound)
        }

        let (unknownMethodRes, _) = try await send(server, MCPRequest(id: .int(20), method: "resources/write"))
        #expect(unknownMethodRes.error?.code == LocalMCPServer.errorMethodNotFound)

        let parseErrorData = await server.handleMessage(Data("not json".utf8))
        let parseError = try JSONDecoder().decode(MCPResponse.self, from: parseErrorData)
        #expect(parseError.error?.code == LocalMCPServer.errorParseError)
    }
}
