import Foundation
import Testing
@testable import GradleLensCore

@Suite("Milestone 6 sharing and scoped local query review")
struct Milestone6ReviewTests {
    @Test("Shared comparison file and scoped MCP query reproduce identical findings without exposing unselected projects")
    func sharedFileAndScopedMCPReproduceSameFindings() async throws {
        let store = try BuildHistoryStore.inMemory()
        let allowedProject = GradleProject(
            rootPath: "/Users/alice/dev/shop",
            name: "shop",
            lastOpenedAt: .now,
            source: .manual
        )
        let deniedProject = GradleProject(
            rootPath: "/Users/alice/dev/payroll-secret",
            name: "payroll-secret",
            lastOpenedAt: .now,
            source: .manual
        )
        try await store.upsertProject(allowedProject)
        try await store.upsertProject(deniedProject)

        func makeDetail(
            project: GradleProject,
            id: UUID,
            startedAt: Date,
            duration: TimeInterval,
            renderResult: TaskResult,
            renderDuration: TimeInterval,
            changedInputs: [String]?
        ) -> BuildDetail {
            var context = RunContext(basis: .client)
            context.schema = ReportContract.clientSchemaVersion
            context.source = .launcher
            context.collectorVersion = ReportContract.collectorVersion
            context.jdk = "21.0.10"
            context.workers = 3
            context.flags = ["build cache", "parallel"]
            let record = BuildRecord(
                id: id,
                projectID: project.id,
                startedAt: startedAt,
                duration: duration,
                outcome: .succeeded,
                requestedTasks: ["verifyShop"],
                gradleVersion: "9.8.2",
                scanPath: "\(project.rootPath)/.gradle/gradlelens/runs/scan-\(id.uuidString).json",
                gitBranch: "main",
                gitCommit: "0123456789abcdef0123456789abcdef01234567",
                context: context
            )
            let tasks = [
                ProfileTask(
                    path: ":checkout:render",
                    duration: renderDuration,
                    result: renderResult,
                    startOffset: 0.2,
                    reasons: renderResult == .executed ? ["Input changed"] : [],
                    changedInputs: changedInputs
                ),
                ProfileTask(path: ":verifyShop", duration: 0.4, result: .executed, startOffset: 0.2 + renderDuration),
            ]
            let report = ProfileReport(
                sourcePath: record.scanPath ?? "",
                startedAt: startedAt,
                requestedTasks: ["verifyShop"],
                summary: ProfileSummary(
                    totalBuildTime: duration,
                    startup: 0,
                    settingsAndBuildSrc: 0,
                    loadingProjects: 0,
                    configuringProjects: 0,
                    artifactTransforms: 0,
                    taskExecution: 0,
                    available: []
                ),
                configuration: [],
                dependencyResolution: [],
                artifactTransforms: [],
                projectTotals: [],
                tasks: tasks,
                declaredOutcome: .succeeded
            )
            return BuildDetail(record: record, report: report)
        }

        let baselineID = UUID()
        let candidateID = UUID()
        let deniedID = UUID()
        let baseline = makeDetail(
            project: allowedProject,
            id: baselineID,
            startedAt: Date(timeIntervalSince1970: 1_787_001_000),
            duration: 2.0,
            renderResult: .fromCache,
            renderDuration: 0.2,
            changedInputs: nil
        )
        let candidate = makeDetail(
            project: allowedProject,
            id: candidateID,
            startedAt: Date(timeIntervalSince1970: 1_787_002_000),
            duration: 5.5,
            renderResult: .executed,
            renderDuration: 3.7,
            changedInputs: ["edition"]
        )
        let denied = makeDetail(
            project: deniedProject,
            id: deniedID,
            startedAt: Date(timeIntervalSince1970: 1_787_003_000),
            duration: 9.0,
            renderResult: .executed,
            renderDuration: 5.0,
            changedInputs: ["salaryTable"]
        )

        try await store.save(baseline, stamp: "6/100/1")
        try await store.save(candidate, stamp: "6/100/2")
        try await store.save(denied, stamp: "6/100/3")

        // 1. Export comparison to a portable file and import in an isolated workspace.
        let exporter = PortableScanExporter()
        let preview = try exporter.preview(baseline: baseline, candidate: candidate, projectName: "shop")
        let exportedBytes = try exporter.exportData(from: preview)
        let exportedText = String(decoding: exportedBytes, as: UTF8.self)
        #expect(!exportedText.contains("payroll-secret"))
        #expect(!exportedText.contains("/Users/alice"))

        let imported = try PortableScanImporter().importData(exportedBytes)
        let fileComparison = try #require(imported.comparison)
        #expect(abs(fileComparison.durationDelta - 3.5) < 0.0001)
        #expect(fileComparison.cacheFlips.map(\.path) == [":checkout:render"])
        #expect(imported.isImportedSharedScan)
        #expect(imported.isolatedProjectID.hasPrefix("imported://"))

        // 2. Reproduce the same comparison through a scoped local MCP server.
        let policy = MCPAccessPolicy(enabled: true, allowedProjectIDs: [allowedProject.id])
        let mcp = LocalMCPServer(historyStore: store, policy: policy)

        let compareReq = Data("""
        {
          "jsonrpc": "2.0",
          "id": 1,
          "method": "tools/call",
          "params": {
            "name": "compare_builds",
            "arguments": {
              "project_id": "\(allowedProject.id)",
              "baseline_run_id": "\(baselineID.uuidString)",
              "candidate_run_id": "\(candidateID.uuidString)"
            }
          }
        }
        """.utf8)
        let compareRespData = await mcp.handleMessage(compareReq)
        let compareRespText = String(decoding: compareRespData, as: UTF8.self)
        #expect(compareRespText.contains(":checkout:render"))
        #expect(compareRespText.contains("3.5"))
        #expect(!compareRespText.contains("payroll-secret"))

        // 3. Unselected project is denied with zero data leaked.
        let deniedReq = Data("""
        {
          "jsonrpc": "2.0",
          "id": 2,
          "method": "tools/call",
          "params": {
            "name": "list_runs",
            "arguments": { "project_id": "\(deniedProject.id)" }
          }
        }
        """.utf8)
        let deniedRespData = await mcp.handleMessage(deniedReq)
        let deniedRespText = String(decoding: deniedRespData, as: UTF8.self)
        #expect(deniedRespText.contains("-32003"))
        #expect(!deniedRespText.contains(deniedID.uuidString))
        #expect(!deniedRespText.contains("salaryTable"))
    }
}
