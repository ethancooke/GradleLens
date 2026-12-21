import Foundation
import Testing
@testable import GradleLensCore

@Suite("Cache eligibility")
struct CacheEligibilityTests {
    private func makeV2JSON(
        id: String = "11111111-2222-4333-8444-555555555555",
        tasks: String,
        flags: String = "[]"
    ) -> Data {
        Data("""
        {
          "schemaVersion": 2,
          "collectorVersion": "0.2.0",
          "id": "\(id)",
          "observedMs": 1787000010000,
          "outcome": "succeeded",
          "failure": null,
          "partial": false,
          "scriptFailed": false,
          "requests": ["build"],
          "exclusions": [],
          "directory": "",
          "gradle": "9.8.2",
          "jdk": "21.0.10",
          "flags": \(flags),
          "branch": null,
          "commit": null,
          "tasks": \(tasks)
        }
        """.utf8)
    }

    @Test("Decodes all four cache eligibility states and allowlisted reasons")
    func decodesAllFourStates() throws {
        let data = makeV2JSON(tasks: """
        [
          {
            "path": ":cacheable",
            "result": "fromCache",
            "startMs": 1787000001000,
            "endMs": 1787000001200,
            "incremental": false,
            "reasons": [],
            "changedInputs": [],
            "cacheEligibility": "cacheable",
            "cacheEligibilityReason": "Restored from build cache"
          },
          {
            "path": ":disabled",
            "result": "executed",
            "startMs": 1787000001200,
            "endMs": 1787000001400,
            "incremental": false,
            "reasons": ["No previous execution history"],
            "changedInputs": [],
            "cacheEligibility": "disabled",
            "cacheEligibilityReason": "Build cache disabled for this build"
          },
          {
            "path": ":noOutputs",
            "result": "executed",
            "startMs": 1787000001400,
            "endMs": 1787000001600,
            "incremental": false,
            "reasons": ["No declared outputs"],
            "changedInputs": [],
            "cacheEligibility": "ineligible",
            "cacheEligibilityReason": "No declared outputs"
          },
          {
            "path": ":unknown",
            "result": "upToDate",
            "startMs": 1787000001600,
            "endMs": 1787000001800,
            "incremental": false,
            "reasons": [],
            "changedInputs": [],
            "cacheEligibility": "unknown",
            "cacheEligibilityReason": "Cache eligibility not exposed by task event"
          }
        ]
        """)
        let detail = try EventParser().parse(data, path: "scan-test.json", project: "/tmp/proj")
        let tasks = try #require(detail.report?.tasks)
        #expect(tasks.count == 4)

        #expect(tasks[0].cacheEligibility == .cacheable)
        #expect(tasks[0].cacheEligibilityReason == "Restored from build cache")
        #expect(tasks[1].cacheEligibility == .disabled)
        #expect(tasks[1].cacheEligibilityReason == "Build cache disabled for this build")
        #expect(tasks[2].cacheEligibility == .ineligible)
        #expect(tasks[2].cacheEligibilityReason == "No declared outputs")
        #expect(tasks[3].cacheEligibility == .unknown)
        #expect(tasks[3].cacheEligibilityReason == "Cache eligibility not exposed by task event")

        let summary = CacheEligibilitySummary(tasks: tasks)
        #expect(summary.total == 4)
        #expect(summary.cacheable == 1)
        #expect(summary.disabled == 1)
        #expect(summary.ineligible == 1)
        #expect(summary.unknown == 1)
        #expect(summary.fromCache == 1)
        #expect(summary.upToDate == 1)
        #expect(summary.executed == 2)
        #expect(summary.observedCacheHits == 1)
        #expect(summary.provenCacheMisses == 0)
        #expect(summary.hasObservedEligibility)
    }

    @Test("Drops non-allowlisted raw reasons and enforces fromCache invariant")
    func sanitizesReasonsAndEnforcesFromCacheInvariant() throws {
        let data = makeV2JSON(tasks: """
        [
          {
            "path": ":restored",
            "result": "fromCache",
            "startMs": 1787000001000,
            "endMs": 1787000001200,
            "incremental": false,
            "reasons": [],
            "changedInputs": [],
            "cacheEligibility": "disabled",
            "cacheEligibilityReason": "/Users/alice/secret-token.txt leaked"
          },
          {
            "path": ":executedRaw",
            "result": "executed",
            "startMs": 1787000001200,
            "endMs": 1787000001400,
            "incremental": false,
            "reasons": [],
            "changedInputs": [],
            "cacheEligibility": "ineligible",
            "cacheEligibilityReason": "password=hunter2 at /private/path"
          }
        ]
        """)
        let detail = try EventParser().parse(data, path: "scan-test.json", project: "/tmp/proj")
        let tasks = try #require(detail.report?.tasks)

        #expect(tasks[0].cacheEligibility == .cacheable)
        #expect(tasks[0].cacheEligibilityReason == "Restored from build cache")
        #expect(tasks[1].cacheEligibility == .ineligible)
        #expect(tasks[1].cacheEligibilityReason == nil)
    }

    @Test("Pre-2.2 reports without eligibility fields decode cleanly as nil and never guess cache hits or misses")
    func pre22ReportsDecodeCleanly() throws {
        let data = makeV2JSON(tasks: """
        [
          {
            "path": ":upToDateTask",
            "result": "upToDate",
            "startMs": 1787000001000,
            "endMs": 1787000001200,
            "incremental": false,
            "reasons": [],
            "changedInputs": []
          },
          {
            "path": ":executedTask",
            "result": "executed",
            "startMs": 1787000001200,
            "endMs": 1787000001400,
            "incremental": false,
            "reasons": ["No previous execution history"],
            "changedInputs": []
          }
        ]
        """)
        let detail = try EventParser().parse(data, path: "scan-legacy.json", project: "/tmp/proj")
        let tasks = try #require(detail.report?.tasks)
        #expect(tasks[0].cacheEligibility == nil)
        #expect(tasks[0].cacheEligibilityReason == nil)
        #expect(tasks[1].cacheEligibility == nil)
        #expect(tasks[1].cacheEligibilityReason == nil)

        let summary = CacheEligibilitySummary(tasks: tasks)
        #expect(summary.total == 2)
        #expect(summary.cacheable == 0)
        #expect(summary.disabled == 0)
        #expect(summary.ineligible == 0)
        #expect(summary.unknown == 2)
        #expect(summary.fromCache == 0)
        #expect(summary.upToDate == 1)
        #expect(summary.executed == 1)
        #expect(summary.observedCacheHits == 0)
        #expect(summary.provenCacheMisses == 0)
        #expect(!summary.hasObservedEligibility)
    }

    @Test("Up-to-date never counts as a cache hit and executed never counts as a proven cache miss")
    func strictInvariants() {
        let tasks: [ProfileTask] = [
            ProfileTask(path: ":a", duration: 0.1, result: .upToDate, cacheEligibility: .cacheable, cacheEligibilityReason: "Restored from build cache"),
            ProfileTask(path: ":b", duration: 0.2, result: .executed, cacheEligibility: .cacheable),
            ProfileTask(path: ":c", duration: 0.1, result: .executed, cacheEligibility: nil),
            ProfileTask(path: ":d", duration: 0.1, result: .upToDate, cacheEligibility: nil),
            ProfileTask(path: ":e", duration: 0.05, result: .fromCache, cacheEligibility: nil),
        ]
        let summary = CacheEligibilitySummary(tasks: tasks)
        #expect(summary.fromCache == 1)
        #expect(summary.observedCacheHits == 1)
        #expect(summary.upToDate == 2)
        #expect(summary.executed == 2)
        #expect(summary.provenCacheMisses == 0)
        #expect(summary.cacheable == 3)
        #expect(summary.unknown == 2)
    }

    @Test("ProfileTask JSON round-trip preserves optional fields and decodes older snapshots")
    func profileTaskCodableBackwardsCompatibility() throws {
        let oldJSON = Data("""
        {
          "path": ":compile",
          "duration": 1.25,
          "result": "upToDate",
          "rawResult": "UP-TO-DATE",
          "reasons": []
        }
        """.utf8)
        let decodedOld = try JSONDecoder().decode(ProfileTask.self, from: oldJSON)
        #expect(decodedOld.cacheEligibility == nil)
        #expect(decodedOld.cacheEligibilityReason == nil)

        let task = ProfileTask(
            path: ":gen",
            duration: 0.4,
            result: .executed,
            cacheEligibility: .ineligible,
            cacheEligibilityReason: "No declared outputs"
        )
        let encoded = try JSONEncoder().encode(task)
        let decoded = try JSONDecoder().decode(ProfileTask.self, from: encoded)
        #expect(decoded == task)
    }

    @Test("Real Gradle 9 cache eligibility lab output indexes end-to-end", .enabled(if: ProcessInfo.processInfo.environment["GRADLELENS_CACHE_ELIGIBILITY_LAB"] != nil))
    func realGradleCacheEligibilityLab() async throws {
        let labPath = try #require(ProcessInfo.processInfo.environment["GRADLELENS_CACHE_ELIGIBILITY_LAB"])
        let labURL = URL(fileURLWithPath: labPath)
        let fm = FileManager.default
        let scenarioNames = [
            "01-first-build-cache",
            "02-repeat-up-to-date",
            "04-after-clean-from-cache",
            "05-no-build-cache",
            "09-cc-reuse-up-to-date",
            "11-cc-reuse-from-cache",
            "12-cc-with-no-build-cache",
        ]

        let indexer = BuildIndexer()
        var byScenario: [String: BuildDetail] = [:]
        for name in scenarioNames {
            let projDir = labURL.appendingPathComponent("scenarios/\(name)")
            let runsDir = projDir.appendingPathComponent(".gradle/gradlelens/runs")
            let files = try fm.contentsOfDirectory(at: runsDir, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix("scan-") && $0.pathExtension == "json" }
            #expect(files.count == 1, "Expected 1 report for \(name), found \(files.count)")
            let store = try BuildHistoryStore.inMemory()
            let project = GradleProject(rootPath: projDir.path, name: name, lastOpenedAt: .now, source: .manual)
            try await store.upsertProject(project)
            let (result, _) = try await indexer.index(project: project, store: store)
            #expect(result.issues.isEmpty, "Unexpected index issues for \(name): \(result.issues.joined(separator: "; "))")
            let builds = try await store.builds(forProjectID: project.id)
            let record = try #require(builds.first)
            let detail = try await store.detail(for: record)
            byScenario[name] = detail
        }

        // 01: First execution with --build-cache
        let first = try #require(byScenario["01-first-build-cache"]?.report)
        let firstByPath = Dictionary(uniqueKeysWithValues: first.tasks.map { ($0.path, $0) })
        #expect(firstByPath[":noOutputsTask"]?.cacheEligibility == .ineligible)
        #expect(firstByPath[":noOutputsTask"]?.cacheEligibilityReason == "No declared outputs")
        #expect(firstByPath[":cacheableTask"]?.result == .executed)
        #expect(firstByPath[":cacheableTask"]?.cacheEligibility == .unknown)
        #expect(CacheEligibilitySummary(tasks: first.tasks).provenCacheMisses == 0)

        // 02: Repeat unchanged -> upToDate never counts as a cache hit
        let repeatRun = try #require(byScenario["02-repeat-up-to-date"]?.report)
        let repeatByPath = Dictionary(uniqueKeysWithValues: repeatRun.tasks.map { ($0.path, $0) })
        #expect(repeatByPath[":cacheableTask"]?.result == .upToDate)
        #expect(repeatByPath[":cacheableTask"]?.cacheEligibility == .unknown)
        #expect(repeatByPath[":noOutputsTask"]?.cacheEligibility == .ineligible)
        let repeatSummary = CacheEligibilitySummary(tasks: repeatRun.tasks)
        #expect(repeatSummary.observedCacheHits == 0)
        #expect(repeatSummary.upToDate == 3)

        // 04: After clean -> restored from cache
        let restored = try #require(byScenario["04-after-clean-from-cache"]?.report)
        let restoredByPath = Dictionary(uniqueKeysWithValues: restored.tasks.map { ($0.path, $0) })
        #expect(restoredByPath[":cacheableTask"]?.result == .fromCache)
        #expect(restoredByPath[":cacheableTask"]?.cacheEligibility == .cacheable)
        #expect(restoredByPath[":cacheableTask"]?.cacheEligibilityReason == "Restored from build cache")
        #expect(restoredByPath[":noOutputsTask"]?.cacheEligibility == .ineligible)
        #expect(restoredByPath[":nonCacheableTask"]?.result == .executed)
        #expect(restoredByPath[":nonCacheableTask"]?.cacheEligibility == .unknown)
        #expect(restoredByPath[":cacheIfFalseTask"]?.result == .executed)
        #expect(restoredByPath[":cacheIfFalseTask"]?.cacheEligibility == .unknown)
        let restoredSummary = CacheEligibilitySummary(tasks: restored.tasks)
        #expect(restoredSummary.observedCacheHits == 1)

        // 05: --no-build-cache (without CC) -> disabled for tasks without explicit ineligibility
        let disabled = try #require(byScenario["05-no-build-cache"]?.report)
        let disabledByPath = Dictionary(uniqueKeysWithValues: disabled.tasks.map { ($0.path, $0) })
        #expect(disabledByPath[":cacheableTask"]?.cacheEligibility == .disabled)
        #expect(disabledByPath[":cacheableTask"]?.cacheEligibilityReason == "Build cache disabled for this build")
        #expect(disabledByPath[":noOutputsTask"]?.cacheEligibility == .ineligible)
        #expect(disabledByPath[":noOutputsTask"]?.cacheEligibilityReason == "No declared outputs")

        // 09: CC reuse upToDate -> not counted as hit; CC flag makes non-restored state unconfirmed
        let ccUpToDate = try #require(byScenario["09-cc-reuse-up-to-date"]?.report)
        let ccUpToDateByPath = Dictionary(uniqueKeysWithValues: ccUpToDate.tasks.map { ($0.path, $0) })
        #expect(ccUpToDateByPath[":cacheableTask"]?.result == .upToDate)
        #expect(ccUpToDateByPath[":cacheableTask"]?.cacheEligibility == .unknown)
        #expect(ccUpToDateByPath[":cacheableTask"]?.cacheEligibilityReason == "Unconfirmed with configuration cache")
        #expect(ccUpToDateByPath[":noOutputsTask"]?.cacheEligibility == .ineligible)
        #expect(CacheEligibilitySummary(tasks: ccUpToDate.tasks).observedCacheHits == 0)

        // 11: CC reuse restored from cache -> proves cacheable even with CC active!
        let ccRestored = try #require(byScenario["11-cc-reuse-from-cache"]?.report)
        let ccRestoredByPath = Dictionary(uniqueKeysWithValues: ccRestored.tasks.map { ($0.path, $0) })
        #expect(ccRestoredByPath[":cacheableTask"]?.result == .fromCache)
        #expect(ccRestoredByPath[":cacheableTask"]?.cacheEligibility == .cacheable)
        #expect(ccRestoredByPath[":cacheableTask"]?.cacheEligibilityReason == "Restored from build cache")
        #expect(ccRestoredByPath[":noOutputsTask"]?.cacheEligibility == .ineligible)
        #expect(CacheEligibilitySummary(tasks: ccRestored.tasks).observedCacheHits == 1)

        // 12: CC reuse with --no-build-cache -> must NOT report stale buildCacheEnabled=true or misclassify
        let ccNoCache = try #require(byScenario["12-cc-with-no-build-cache"]?.report)
        let ccNoCacheByPath = Dictionary(uniqueKeysWithValues: ccNoCache.tasks.map { ($0.path, $0) })
        #expect(ccNoCacheByPath[":cacheableTask"]?.cacheEligibility == .unknown)
        #expect(ccNoCacheByPath[":cacheableTask"]?.cacheEligibilityReason == "Unconfirmed with configuration cache")
        #expect(ccNoCacheByPath[":noOutputsTask"]?.cacheEligibility == .ineligible)
    }
}
