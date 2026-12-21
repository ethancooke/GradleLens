import Foundation
@testable import GradleLensCore
import Testing

@Suite("ConfigurationAttribution")
struct ConfigurationAttributionTests {
    @Test("Nested plugin and callback costs never inflate project totals")
    func nestedCostsDoNotInflateTotals() {
        let slowPlugin = ConfigurationCostNode(
            id: ":slow-app#plugin-slow",
            name: "com.example.slow-convention",
            kind: .plugin,
            inclusiveDuration: 0.350
        )
        let slowCallback = ConfigurationCostNode(
            id: ":slow-app#after-evaluate",
            name: "afterEvaluate",
            kind: .callback,
            inclusiveDuration: 0.150
        )
        let slowApp = ConfigurationCostNode(
            id: ":slow-app",
            name: ":slow-app",
            kind: .project,
            inclusiveDuration: 0.550,
            children: [slowPlugin, slowCallback]
        )
        let fastLib = ConfigurationCostNode(
            id: ":fast-lib",
            name: ":fast-lib",
            kind: .project,
            inclusiveDuration: 0.020
        )
        let plainUtil = ConfigurationCostNode(
            id: ":plain-util",
            name: ":plain-util",
            kind: .project,
            inclusiveDuration: 0.015
        )

        let report = ConfigurationAttributionReport(
            coverage: .observed,
            settingsDuration: 0.010,
            totalProjectEvaluationDuration: 0.600,
            projects: [fastLib, plainUtil, slowApp]
        )

        #expect(abs(slowApp.nestedDuration - 0.500) < 0.0001)
        #expect(abs(slowApp.selfDuration - 0.050) < 0.0001)
        #expect(slowApp.hasOverlapOverflow == false)
        #expect(report.hasAnyOverlapOverflow == false)

        // Must sum top-level projects only: 0.550 + 0.020 + 0.015 = 0.585 (NEVER 1.085).
        #expect(abs(report.summedProjectDuration - 0.585) < 0.0001)
        #expect(report.slowestProjects.map(\.name) == [":slow-app", ":fast-lib", ":plain-util"])

        let topNested = report.topNestedContributors
        #expect(topNested.count == 2)
        #expect(topNested[0].projectName == ":slow-app")
        #expect(topNested[0].node.name == "com.example.slow-convention")
        #expect(topNested[0].node.kind == .plugin)
        #expect(topNested[1].node.name == "afterEvaluate")
        #expect(topNested[1].node.kind == .callback)
    }

    @Test("Overlap overflow flags parent and clamps selfDuration to zero")
    func overlapOverflowGuard() {
        let childA = ConfigurationCostNode(
            id: "a",
            name: "plugin-a",
            kind: .plugin,
            inclusiveDuration: 0.300
        )
        let childB = ConfigurationCostNode(
            id: "b",
            name: "callback-b",
            kind: .callback,
            inclusiveDuration: 0.250
        )
        let parent = ConfigurationCostNode(
            id: ":overlapping",
            name: ":overlapping",
            kind: .project,
            inclusiveDuration: 0.400,
            children: [childA, childB]
        )

        #expect(parent.rawChildrenDuration == 0.550)
        #expect(parent.nestedDuration == 0.400)
        #expect(parent.selfDuration == 0)
        #expect(parent.hasOverlapOverflow == true)

        let report = ConfigurationAttributionReport(
            coverage: .observed,
            projects: [parent]
        )
        #expect(report.hasAnyOverlapOverflow == true)
        #expect(report.summedProjectDuration == 0.400)
    }

    @Test("Configuration-cache reuse yields missing coverage without fabricated 0ms timings")
    func configurationCacheReuseIsMissing() throws {
        let missing = ConfigurationAttributionReport.missingConfigurationCacheReuse()
        #expect(missing.coverage == .missing)
        #expect(missing.settingsDuration == nil)
        #expect(missing.totalProjectEvaluationDuration == nil)
        #expect(missing.projects.isEmpty)
        #expect(missing.summedProjectDuration == 0)

        let json = """
        {
          "schemaVersion": 1,
          "coverage": "Missing",
          "source": "configuration-cache-reuse",
          "settingsDuration": 0.0,
          "totalProjectEvaluationDuration": 0.0,
          "projects": []
        }
        """.data(using: .utf8)!
        let parsed = try ConfigurationAttributionParser.parse(jsonData: json)
        #expect(parsed.coverage == .missing)
        #expect(parsed.settingsDuration == nil)
        #expect(parsed.totalProjectEvaluationDuration == nil)
        #expect(parsed.projects.isEmpty)
    }

    @Test("Adapter builds cleanly from ProfileReport.configuration")
    func profileReportAdapter() {
        let entries = [
            NamedDuration(name: ":fast-lib", duration: 0.030),
            NamedDuration(name: ":slow-app", duration: 0.520),
            NamedDuration(name: ":", duration: 0.012),
        ]
        let report = ConfigurationAttributionParser.fromProfileConfiguration(
            entries,
            settingsDuration: 0.045,
            totalProjectEvaluationDuration: 0.600
        )
        #expect(report.coverage == .observed)
        #expect(report.settingsDuration == 0.045)
        #expect(report.totalProjectEvaluationDuration == 0.600)
        #expect(report.slowestProjects.map(\.name) == [":slow-app", ":fast-lib", ":"])
        #expect(abs(report.summedProjectDuration - 0.562) < 0.0001)
        #expect(report.topNestedContributors.isEmpty)

        let empty = ConfigurationAttributionParser.fromProfileConfiguration([])
        #expect(empty.coverage == .missing)
        #expect(empty.settingsDuration == nil)
        #expect(empty.totalProjectEvaluationDuration == nil)

        let phaseOnly = ConfigurationAttributionParser.fromProfileConfiguration(
            [],
            settingsDuration: 0.080
        )
        #expect(phaseOnly.coverage == .partial)
        #expect(phaseOnly.settingsDuration == 0.080)
        #expect(phaseOnly.projects.isEmpty)
    }

    @Test("Parser rejects unsupported schemaVersion and negative durations")
    func parserValidation() {
        let badSchema = """
        { "schemaVersion": 99, "coverage": "Observed", "projects": [] }
        """.data(using: .utf8)!
        #expect(throws: GradleLensError.self) {
            try ConfigurationAttributionParser.parse(jsonData: badSchema)
        }

        let negativeDuration = """
        {
          "schemaVersion": 1,
          "coverage": "Observed",
          "projects": [
            { "id": ":bad", "name": ":bad", "kind": "project", "inclusiveDuration": -0.5, "children": [] }
          ]
        }
        """.data(using: .utf8)!
        #expect(throws: GradleLensError.self) {
            try ConfigurationAttributionParser.parse(jsonData: negativeDuration)
        }
    }

    @Test(
        "Real Gradle 9 lab validates slow-app attribution, no double-counting, and CC reuse missing coverage",
        .enabled(if: ProcessInfo.processInfo.environment["GRADLELENS_CONFIG_ATTR_LAB"] != nil)
    )
    func gradle9LabValidation() throws {
        let labPath = try #require(ProcessInfo.processInfo.environment["GRADLELENS_CONFIG_ATTR_LAB"])
        let labURL = URL(fileURLWithPath: labPath)
        let summaryData = try Data(contentsOf: labURL.appendingPathComponent("probe-summary.json"))
        let summary = try #require(JSONSerialization.jsonObject(with: summaryData) as? [String: Any])

        // 1. Validate no-cc report.
        let noCcData = try Data(contentsOf: labURL.appendingPathComponent("report-no-cc.json"))
        let noCcReport = try ConfigurationAttributionParser.parse(jsonData: noCcData)
        #expect(noCcReport.coverage == .observed)
        #expect(noCcReport.projects.count == 4)
        #expect(noCcReport.slowestProjects.first?.name == ":slow-app")

        let slowApp = try #require(noCcReport.projects.first { $0.name == ":slow-app" })
        let fastLib = try #require(noCcReport.projects.first { $0.name == ":fast-lib" })
        let plainUtil = try #require(noCcReport.projects.first { $0.name == ":plain-util" })

        // :slow-app includes ~350ms apply + ~150ms afterEvaluate (~500ms total), dominating fast siblings.
        #expect(slowApp.inclusiveDuration >= 0.450)
        #expect(fastLib.inclusiveDuration < 0.100)
        #expect(plainUtil.inclusiveDuration < 0.100)
        #expect(slowApp.inclusiveDuration > fastLib.inclusiveDuration * 5)
        #expect(slowApp.inclusiveDuration > plainUtil.inclusiveDuration * 5)

        // Nested children must NOT inflate :slow-app inclusiveDuration or summedProjectDuration.
        #expect(!slowApp.children.isEmpty)
        #expect(abs((slowApp.selfDuration + slowApp.nestedDuration) - slowApp.inclusiveDuration) < 0.0001)
        #expect(slowApp.hasOverlapOverflow == false)

        let expectedTopLevelSum = noCcReport.projects.reduce(0.0) { $0 + $1.inclusiveDuration }
        #expect(abs(noCcReport.summedProjectDuration - expectedTopLevelSum) < 0.0001)

        // 2. Validate CC store report also captured :slow-app cleanly.
        let ccStoreData = try Data(contentsOf: labURL.appendingPathComponent("report-cc-store.json"))
        let ccStoreReport = try ConfigurationAttributionParser.parse(jsonData: ccStoreData)
        #expect(ccStoreReport.coverage == .observed)
        #expect(ccStoreReport.slowestProjects.first?.name == ":slow-app")

        // 3. Validate CC reuse skipped configuration callbacks and wrote NO report -> missing coverage.
        let reuseExists = summary["ccReuseReportExists"] as? Bool ?? true
        #expect(reuseExists == false)
        let ccReuse = try #require(summary["ccReuse"] as? [String: Any])
        let ccReuseMessage = ccReuse["configurationCacheMessage"] as? String ?? ""
        #expect(ccReuseMessage.contains("Configuration cache entry reused"))
        let reuseProjects = ccReuse["projects"] as? [[String: Any]] ?? []
        #expect(reuseProjects.isEmpty)

        let missingReport = ConfigurationAttributionReport.missingConfigurationCacheReuse()
        #expect(missingReport.coverage == .missing)
        #expect(missingReport.settingsDuration == nil)
        #expect(missingReport.totalProjectEvaluationDuration == nil)
    }
}
