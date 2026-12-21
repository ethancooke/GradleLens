import Foundation
import Testing
@testable import GradleLensCore

@Suite("Cache operations")
struct CacheOperationsTests {
    private func fixtureData(_ name: String) throws -> Data {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures")
            .appendingPathComponent("\(name).json")
        return try Data(contentsOf: url)
    }

    @Test("Decodes local cache operations fixture and computes accurate summary")
    func decodesLocalFixture() throws {
        let report = try CacheOperationsParser.parse(try fixtureData("cache-ops-local"))
        #expect(report.schemaVersion == 1)
        #expect(report.coverage == .observed)
        #expect(report.operations.count == 5)

        let summary = CacheOperationsSummary(report: report)
        #expect(summary.localLoads == 3)
        #expect(summary.localHits == 2)
        #expect(summary.localMisses == 1)
        #expect(summary.localStores == 1)
        #expect(summary.localFailures == 0)
        #expect(summary.remoteLoads == 0)
        #expect(summary.remoteHits == 0)
        #expect(summary.remoteMisses == 0)
        #expect(summary.remoteStores == 0)
        #expect(summary.remoteFailures == 0)
        #expect(summary.unknownLocationOperations == 0)

        let loadDuration = try #require(summary.totalLoadDuration)
        #expect(abs(loadDuration - 0.065) < 0.0001)
        let storeDuration = try #require(summary.totalStoreDuration)
        #expect(abs(storeDuration - 0.035) < 0.0001)
        #expect(summary.totalArchiveBytesLoaded == 196_608)
        #expect(summary.totalArchiveBytesStored == 92_160)

        let hitRate = try #require(summary.observedHitRate)
        #expect(abs(hitRate - (2.0 / 3.0)) < 0.0001)
    }

    @Test("Decodes remote cache operations fixture with safe error category")
    func decodesRemoteFixture() throws {
        let data = try fixtureData("cache-ops-remote")
        let raw = String(decoding: data, as: UTF8.self)
        #expect(!raw.contains("http://"))
        #expect(!raw.contains("https://"))
        #expect(!raw.contains("Bearer"))

        let report = try CacheOperationsParser.parse(data)
        #expect(report.coverage == .observed)
        #expect(report.operations.count == 5)

        let summary = CacheOperationsSummary(report: report)
        #expect(summary.localLoads == 2)
        #expect(summary.localHits == 0)
        #expect(summary.localMisses == 2)
        #expect(summary.remoteLoads == 2)
        #expect(summary.remoteHits == 1)
        #expect(summary.remoteMisses == 0)
        #expect(summary.remoteStores == 1)
        #expect(summary.remoteFailures == 1)

        let failedOp = try #require(report.operations.first { $0.outcome == .failed })
        #expect(failedOp.location == .remote)
        #expect(failedOp.errorCategory == "timeout")

        let hitRate = try #require(summary.observedHitRate)
        #expect(abs(hitRate - (1.0 / 3.0)) < 0.0001)

        let remoteHit = try #require(report.operations.first { $0.location == .remote && $0.outcome == .hit })
        let origin = CacheOriginResolver.resolve(
            for: remoteHit,
            targetProjectPath: "/tmp/app",
            targetStartedAt: Date(timeIntervalSince1970: 2000),
            history: []
        )
        #expect(origin == .unverified(reason: .remoteProducerUnavailable))
    }

    @Test("Observed hit rate is nil when no hits or misses were observed")
    func hitRateNilWithoutLoadOutcomes() {
        let report = CacheOperationsReport(
            operations: [
                CacheOperation(taskPath: ":a", kind: .store, location: .local, outcome: .stored, cacheKey: "0123456789abcdef")
            ],
            coverage: .observed
        )
        let summary = CacheOperationsSummary(report: report)
        #expect(summary.observedHitRate == nil)
        #expect(summary.totalLoadDuration == nil)
    }

    @Test("CacheKeyChange distinguishes changed, unchanged, and unobserved keys")
    func comparesCacheKeys() {
        let keyA = "5239d4572084ee43a9da81fb0befd9a1"
        let keyB = "65c61d59ec7bc2357da8cfb16740c859"

        #expect(CacheKeyChange.compare(taskPath: ":a", previous: keyA, current: keyB) == .changed(taskPath: ":a", previousKey: keyA, currentKey: keyB))
        #expect(CacheKeyChange.compare(taskPath: ":a", previous: keyA, current: keyA) == .unchanged(taskPath: ":a", key: keyA))
        #expect(CacheKeyChange.compare(taskPath: ":a", previous: nil, current: keyA) == .unobserved(taskPath: ":a", previousKey: nil, currentKey: keyA))
        #expect(CacheKeyChange.compare(taskPath: ":a", previous: keyA, current: nil) == .unobserved(taskPath: ":a", previousKey: keyA, currentKey: nil))

        let prev = CacheOperationsReport(
            operations: [
                CacheOperation(taskPath: ":changed", kind: .store, location: .local, outcome: .stored, cacheKey: keyA),
                CacheOperation(taskPath: ":same", kind: .load, location: .local, outcome: .hit, cacheKey: keyA),
                CacheOperation(taskPath: ":missingKey", kind: .load, location: .local, outcome: .hit, cacheKey: nil),
            ],
            coverage: .partial
        )
        let curr = CacheOperationsReport(
            operations: [
                CacheOperation(taskPath: ":changed", kind: .store, location: .local, outcome: .stored, cacheKey: keyB),
                CacheOperation(taskPath: ":same", kind: .load, location: .local, outcome: .hit, cacheKey: keyA),
                CacheOperation(taskPath: ":missingKey", kind: .load, location: .local, outcome: .hit, cacheKey: keyB),
            ],
            coverage: .partial
        )
        let changes = CacheKeyChange.compare(previous: prev, current: curr)
        #expect(changes == [
            .changed(taskPath: ":changed", previousKey: keyA, currentKey: keyB),
            .unobserved(taskPath: ":missingKey", previousKey: nil, currentKey: keyB),
            .unchanged(taskPath: ":same", key: keyA),
        ])
    }

    @Test("Origin resolver links only on exact matching key in an earlier same-project store")
    func originResolutionRules() {
        let project = "/tmp/example"
        let keyA = "5239d4572084ee43a9da81fb0befd9a1"
        let keyB = "65c61d59ec7bc2357da8cfb16740c859"
        let producerID = UUID(uuidString: "10000000-0000-4000-8000-000000000001")!
        let wrongKeyID = UUID(uuidString: "10000000-0000-4000-8000-000000000002")!
        let laterID = UUID(uuidString: "10000000-0000-4000-8000-000000000003")!
        let otherProjectID = UUID(uuidString: "10000000-0000-4000-8000-000000000004")!

        let t1 = Date(timeIntervalSince1970: 1_000)
        let t2 = Date(timeIntervalSince1970: 1_100)
        let targetTime = Date(timeIntervalSince1970: 1_200)
        let tLater = Date(timeIntervalSince1970: 1_300)

        let history: [CacheOriginSourceRun] = [
            CacheOriginSourceRun(
                runID: producerID,
                projectPath: project,
                startedAt: t1,
                report: CacheOperationsReport(
                    operations: [
                        CacheOperation(taskPath: ":compile", kind: .store, location: .local, outcome: .stored, cacheKey: keyA)
                    ],
                    coverage: .observed
                )
            ),
            CacheOriginSourceRun(
                runID: wrongKeyID,
                projectPath: project,
                startedAt: t2,
                report: CacheOperationsReport(
                    operations: [
                        CacheOperation(taskPath: ":compile", kind: .store, location: .local, outcome: .stored, cacheKey: keyB)
                    ],
                    coverage: .observed
                )
            ),
            CacheOriginSourceRun(
                runID: laterID,
                projectPath: project,
                startedAt: tLater,
                report: CacheOperationsReport(
                    operations: [
                        CacheOperation(taskPath: ":compile", kind: .store, location: .local, outcome: .stored, cacheKey: keyA)
                    ],
                    coverage: .observed
                )
            ),
            CacheOriginSourceRun(
                runID: otherProjectID,
                projectPath: "/tmp/other",
                startedAt: t2,
                report: CacheOperationsReport(
                    operations: [
                        CacheOperation(taskPath: ":compile", kind: .store, location: .local, outcome: .stored, cacheKey: keyA)
                    ],
                    coverage: .observed
                )
            ),
        ]

        // Verified match skips wrong-key, later-run, and other-project runs.
        let matchingHit = CacheOperation(taskPath: ":compile", kind: .load, location: .local, outcome: .hit, cacheKey: keyA)
        let verified = CacheOriginResolver.resolve(for: matchingHit, targetProjectPath: project, targetStartedAt: targetTime, history: history)
        #expect(verified == .verified(producerRunID: producerID, producedAt: t1, cacheKey: keyA, location: .local))

        // Nil cache key must stay unverified.
        let nilKeyHit = CacheOperation(taskPath: ":compile", kind: .load, location: .local, outcome: .hit, cacheKey: nil)
        let unverifiedNil = CacheOriginResolver.resolve(for: nilKeyHit, targetProjectPath: project, targetStartedAt: targetTime, history: history)
        #expect(unverifiedNil == .unverified(reason: .missingCacheKey))

        // Different cache key must never match an earlier run for the same task.
        let differentKeyHit = CacheOperation(taskPath: ":compile", kind: .load, location: .local, outcome: .hit, cacheKey: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        let unverifiedDiff = CacheOriginResolver.resolve(for: differentKeyHit, targetProjectPath: project, targetStartedAt: targetTime, history: history)
        #expect(unverifiedDiff == .unverified(reason: .noMatchingLocalStore))

        // Remote hit with no matching remote store in local history stays unverified.
        let remoteHit = CacheOperation(taskPath: ":compile", kind: .load, location: .remote, outcome: .hit, cacheKey: keyA)
        let unverifiedRemote = CacheOriginResolver.resolve(for: remoteHit, targetProjectPath: project, targetStartedAt: targetTime, history: history)
        #expect(unverifiedRemote == .unverified(reason: .remoteProducerUnavailable))

        // Non-hit operations never link to an origin.
        let missOp = CacheOperation(taskPath: ":compile", kind: .load, location: .local, outcome: .miss, cacheKey: keyA)
        #expect(CacheOriginResolver.resolve(for: missOp, targetProjectPath: project, targetStartedAt: targetTime, history: history) == .unverified(reason: .notAHit))
    }

    @Test("Parser rejects invalid cache keys, negative durations, negative sizes, bad error categories, and unsupported schemas")
    func parserValidationRejections() {
        let payloads: [(String, String)] = [
            ("negative duration", #"{"schemaVersion":1,"coverage":"Observed","operations":[{"taskPath":":a","kind":"load","location":"local","outcome":"hit","cacheKey":"0123456789abcdef","duration":-0.01}]}"#),
            ("negative size", #"{"schemaVersion":1,"coverage":"Observed","operations":[{"taskPath":":a","kind":"store","location":"local","outcome":"stored","cacheKey":"0123456789abcdef","archiveSizeBytes":-1}]}"#),
            ("url in cacheKey", #"{"schemaVersion":1,"coverage":"Observed","operations":[{"taskPath":":a","kind":"load","location":"remote","outcome":"hit","cacheKey":"https://cache.example/abc"}]}"#),
            ("short cacheKey", #"{"schemaVersion":1,"coverage":"Observed","operations":[{"taskPath":":a","kind":"load","location":"local","outcome":"hit","cacheKey":"abc"}]}"#),
            ("url in errorCategory", #"{"schemaVersion":1,"coverage":"Observed","operations":[{"taskPath":":a","kind":"load","location":"remote","outcome":"failed","errorCategory":"https://user:pass@cache.example/key"}]}"#),
            ("credential in errorCategory", #"{"schemaVersion":1,"coverage":"Observed","operations":[{"taskPath":":a","kind":"load","location":"remote","outcome":"failed","errorCategory":"Authorization: Bearer secret"}]}"#),
            ("unsupported schema", #"{"schemaVersion":99,"coverage":"Observed empty","operations":[]}"#),
            ("empty coverage with ops", #"{"schemaVersion":1,"coverage":"Observed empty","operations":[{"taskPath":":a","kind":"load","location":"local","outcome":"hit"}]}"#),
            ("empty taskPath", #"{"schemaVersion":1,"coverage":"Observed","operations":[{"taskPath":"   ","kind":"load","location":"local","outcome":"hit"}]}"#),
        ]

        for (label, json) in payloads {
            #expect(throws: GradleLensError.self, Comment(rawValue: "Expected rejection for \(label)")) {
                _ = try CacheOperationsParser.parse(Data(json.utf8))
            }
        }
    }
}

@Suite("Gradle 9 cache operations probe", .enabled(if: ProcessInfo.processInfo.environment["GRADLELENS_CACHE_OPS_LAB"] != nil))
struct CacheOperationsProbeTests {
    private struct ProbeSummary: Decodable {
        struct InternalListener: Decodable {
            let exists: Bool
            let package: String
        }
        struct OpType: Decodable {
            let name: String
            let exists: Bool
            let package: String
            let isInternal: Bool
        }
        struct Scenario: Decodable {
            let name: String
            let taskPath: String
            let fromCache: Bool
            let upToDate: Bool
            let localEnabled: Bool
            let remotePresent: Bool
            let entriesBefore: [String]
            let entriesAfter: [String]
            let newEntries: [String: Int]
        }

        let gradleVersion: String
        let registryMethods: [String]
        let internalBuildOperationListener: InternalListener
        let internalCacheOperationTypes: [OpType]
        let scenarios: [Scenario]
    }

    @Test("Verifies real Gradle 9 probe scenarios and public API limitations")
    func verifiesProbeSummary() throws {
        let labPath = try #require(ProcessInfo.processInfo.environment["GRADLELENS_CACHE_OPS_LAB"])
        let url = URL(fileURLWithPath: labPath).appendingPathComponent("probe-summary.json")
        let summary = try JSONDecoder().decode(ProbeSummary.self, from: Data(contentsOf: url))

        #expect(summary.gradleVersion.hasPrefix("9."))
        #expect(summary.registryMethods == ["onTaskCompletion(Provider)"])
        #expect(summary.internalBuildOperationListener.exists)
        #expect(summary.internalBuildOperationListener.package.contains(".internal."))
        #expect(summary.internalCacheOperationTypes.count == 4)
        #expect(summary.internalCacheOperationTypes.allSatisfy { $0.isInternal })

        let byName = Dictionary(uniqueKeysWithValues: summary.scenarios.map { ($0.name, $0) })
        let store = try #require(byName["store"])
        let hit = try #require(byName["hit"])
        let keyChange = try #require(byName["key-change"])
        let reuseHit = try #require(byName["reuse-hit"])

        #expect(!store.fromCache && !store.upToDate)
        #expect(store.newEntries.count == 1)
        let keyA = try #require(store.newEntries.keys.first)
        #expect(CacheOperationValidation.isValidCacheKey(keyA))

        #expect(hit.fromCache && hit.upToDate)
        #expect(hit.newEntries.isEmpty)
        #expect(hit.entriesAfter.contains(keyA))

        #expect(!keyChange.fromCache && !keyChange.upToDate)
        #expect(keyChange.newEntries.count == 1)
        let keyB = try #require(keyChange.newEntries.keys.first)
        #expect(CacheOperationValidation.isValidCacheKey(keyB))
        #expect(keyB != keyA)

        #expect(reuseHit.fromCache && reuseHit.upToDate)
        #expect(reuseHit.newEntries.isEmpty)
        #expect(reuseHit.entriesAfter.contains(keyA))
        #expect(reuseHit.entriesAfter.contains(keyB))
    }
}
