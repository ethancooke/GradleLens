import Foundation
import SQLite3
import Testing
@testable import GradleLensCore

@Suite("Searchable build context")
struct SearchableContextTests {
    @Test("Trigger parsing maps known labels and preserves unknown triggers")
    func triggerParsingPreservesUnknown() async throws {
        #expect(BuildTrigger.parse("cli") == .cli)
        #expect(BuildTrigger.parse("  CLI ") == .cli)
        #expect(BuildTrigger.parse("terminal") == .cli)
        #expect(BuildTrigger.parse("ide") == .ide)
        #expect(BuildTrigger.parse("android-studio") == .ide)
        #expect(BuildTrigger.parse("intellij") == .ide)
        #expect(BuildTrigger.parse("ci") == .ci)
        #expect(BuildTrigger.parse("CI") == .ci)
        #expect(BuildTrigger.parse("scheduled") == .scheduled)
        #expect(BuildTrigger.parse("cron") == .scheduled)

        let unknowns: [String?] = [
            nil,
            "",
            "   ",
            "webhook-v2",
            "custom-bot",
            "cli-beta",
            "ide-plugin",
            "ci/cd",
            "manual",
            "unknown",
        ]
        for raw in unknowns {
            #expect(BuildTrigger.parse(raw) == .unknown)
        }

        let decoded = try JSONDecoder().decode(BuildTrigger.self, from: Data(#""future-trigger-99""#.utf8))
        #expect(decoded == .unknown)

        // Verify raw SQLite rows containing unrecognized trigger strings also read back as .unknown.
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gradlelens-trigger-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbURL = tempDir.appendingPathComponent("build_context.sqlite")
        let runID = UUID()
        _ = try await BuildContextStore(databaseURL: dbURL).setTrigger(.ci, for: runID)

        var handle: OpaquePointer?
        #expect(sqlite3_open_v2(dbURL.path, &handle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
        let sql = "UPDATE build_context SET trigger = 'webhook-v2' WHERE run_id = '\(runID.uuidString)';"
        #expect(sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(handle)

        let reopened = try BuildContextStore(databaseURL: dbURL)
        let loaded = try await reopened.metadata(for: runID)
        #expect(loaded?.trigger == .unknown)
    }

    @Test("Local tags normalize, deduplicate, bound, and persist across SQLite reopen")
    func localTagsLifecycleAndPersistence() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gradlelens-tags-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbURL = tempDir.appendingPathComponent("build_context.sqlite")
        let runID = UUID()
        let otherRunID = UUID()

        do {
            let store = try BuildContextStore(databaseURL: dbURL)
            _ = try await store.addTag("  CI-Slow ", to: runID)
            _ = try await store.addTag("ci-slow", to: runID)
            _ = try await store.addTag("alpha:1.0", to: runID)
            _ = try await store.addTag("beta_test", to: otherRunID)
            _ = try await store.setTrigger(.ide, for: runID)

            let saved = try await store.metadata(for: runID)
            #expect(saved?.tags == ["alpha:1.0", "ci-slow"])
            #expect(saved?.trigger == .ide)
            #expect(try await store.allTags() == ["alpha:1.0", "beta_test", "ci-slow"])

            let removed = try await store.removeTag("ALPHA:1.0", from: runID)
            #expect(removed.tags == ["ci-slow"])

            for invalid in ["", "   ", "has space", "bad!tag", "-leading-dash", String(repeating: "a", count: 41)] {
                await #expect(throws: GradleLensError.self) {
                    try await store.addTag(invalid, to: runID)
                }
            }

            let cappedRunID = UUID()
            for index in 0..<BuildContextMetadata.maxTagCount {
                _ = try await store.addTag("tag-\(index)", to: cappedRunID)
            }
            // Re-adding an existing tag remains allowed at the cap.
            _ = try await store.addTag("tag-0", to: cappedRunID)
            await #expect(throws: GradleLensError.self) {
                try await store.addTag("overflow-tag", to: cappedRunID)
            }
        }

        let reopened = try BuildContextStore(databaseURL: dbURL)
        let persisted = try await reopened.metadata(for: runID)
        #expect(persisted?.tags == ["ci-slow"])
        #expect(persisted?.trigger == .ide)
        #expect(try await reopened.allTags().contains("ci-slow"))
        #expect(try await reopened.allTags().contains("beta_test"))

        try await reopened.remove(for: runID)
        #expect(try await reopened.metadata(for: runID) == nil)
    }

    @Test("Approved custom fields enforce allowlist, secret blocking, and value bounds")
    func approvedCustomFieldsEnforcement() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gradlelens-fields-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbURL = tempDir.appendingPathComponent("build_context.sqlite")
        let store = try BuildContextStore(databaseURL: dbURL)
        let runID = UUID()

        let updated = try await store.setCustomField(key: "variant", value: "release", for: runID)
        #expect(updated.customFields["variant"] == "release")

        let customPolicy = ApprovedCustomFieldPolicy(approvedKeys: ["team", "api_token", "signing_key", "auth_mode"])
        #expect(customPolicy.approvedKeys == ["team"])

        let customSaved = try await store.setCustomField(
            key: "team",
            value: "mobile-platform",
            for: runID,
            policy: customPolicy
        )
        #expect(customSaved.customFields["team"] == "mobile-platform")

        // Unapproved key under default policy is rejected.
        await #expect(throws: GradleLensError.self) {
            try await store.setCustomField(key: "unapproved_field", value: "ok", for: runID)
        }

        // Sensitive key names are always blocked even if caller attempts to approve them.
        for sensitiveKey in ["api_token", "password", "signing_key", "client_secret", "auth_mode", "private_cert", "cookie_id", "bearer_ref", "credential"] {
            await #expect(throws: GradleLensError.self) {
                try await store.setCustomField(
                    key: sensitiveKey,
                    value: "safe-value",
                    for: runID,
                    policy: customPolicy
                )
            }
        }

        // Secret values, newlines, control chars, empty values, and overlong values are rejected.
        let rejectedValues = [
            "",
            "   ",
            "line1\nline2",
            "trailing\r",
            "tab\tvalue",
            String(repeating: "x", count: 81),
            "ghp_1234567890abcdefghij",
            "sk-1234567890abcdefghij",
            "https://user:pass@example.com/maven",
            "password=hunter2",
            "Bearer abcdef123456",
            "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.signature_value",
            "/Users/alice/private",
            "https://repo.example.com?token=secret",
        ]
        for badValue in rejectedValues {
            await #expect(throws: GradleLensError.self) {
                try await store.setCustomField(key: "experiment", value: badValue, for: runID)
            }
        }

        // save() strips unapproved and invalid fields rather than storing them.
        let batchRunID = UUID()
        let saved = try await store.save(
            BuildContextMetadata(
                runID: batchRunID,
                tags: ["release"],
                customFields: [
                    "flavor": "prod",
                    "unknown_key": "should-drop",
                    "api_token": "should-drop",
                    "ticket": "line1\nline2",
                ],
                trigger: .ci
            )
        )
        #expect(saved.customFields == ["flavor": "prod"])

        // Custom-policy approved keys survive SQLite reopen.
        let reopened = try BuildContextStore(databaseURL: dbURL)
        let reloaded = try await reopened.metadata(for: runID)
        #expect(reloaded?.customFields["variant"] == "release")
        #expect(reloaded?.customFields["team"] == "mobile-platform")

        // Field count cap at 32.
        let cappedKeys = Set((0..<35).map { "field_\($0)" })
        let cappedPolicy = ApprovedCustomFieldPolicy(approvedKeys: cappedKeys)
        let cappedRunID = UUID()
        for index in 0..<BuildContextMetadata.maxCustomFieldCount {
            _ = try await store.setCustomField(
                key: "field_\(index)",
                value: "v\(index)",
                for: cappedRunID,
                policy: cappedPolicy
            )
        }
        await #expect(throws: GradleLensError.self) {
            try await store.setCustomField(
                key: "field_32",
                value: "overflow",
                for: cappedRunID,
                policy: cappedPolicy
            )
        }
    }

    @Test("Filters runs and comparisons by tag, trigger, custom field, and search text")
    func filterRunsAndComparisons() {
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        let runCI = BuildRecord(
            projectID: "/tmp/app",
            startedAt: baseDate,
            duration: 12.0,
            outcome: .succeeded,
            requestedTasks: [":app:assembleRelease"],
            gitBranch: "main"
        )
        let runCLI = BuildRecord(
            projectID: "/tmp/app",
            startedAt: baseDate.addingTimeInterval(60),
            duration: 18.0,
            outcome: .succeeded,
            requestedTasks: [":app:assembleRelease"],
            gitBranch: "feature/cache"
        )
        let runUnknown = BuildRecord(
            projectID: "/tmp/app",
            startedAt: baseDate.addingTimeInterval(120),
            duration: 9.0,
            outcome: .succeeded,
            requestedTasks: [":core:test"],
            gitBranch: "fix/docs"
        )

        let runs = [runCI, runCLI, runUnknown]
        let metadata: [UUID: BuildContextMetadata] = [
            runCI.id: BuildContextMetadata(
                runID: runCI.id,
                tags: ["nightly", "slow"],
                customFields: ["variant": "release", "env_tier": "prod"],
                trigger: .ci
            ),
            runCLI.id: BuildContextMetadata(
                runID: runCLI.id,
                tags: ["slow", "local-check"],
                customFields: ["variant": "debug"],
                trigger: .cli
            ),
        ]

        let pairCICLI = BuildComparison(
            baseline: runCI,
            candidate: runCLI,
            durationDelta: 6.0,
            phaseDeltas: [],
            sharedTaskDeltas: [],
            appeared: [],
            disappeared: [],
            cacheFlips: []
        )
        let pairCLIUnknown = BuildComparison(
            baseline: runCLI,
            candidate: runUnknown,
            durationDelta: -9.0,
            phaseDeltas: [],
            sharedTaskDeltas: [],
            appeared: [],
            disappeared: [],
            cacheFlips: []
        )
        let comparisons = [pairCICLI, pairCLIUnknown]

        #expect(BuildContextFilter().filterRuns(runs, metadata: metadata).count == 3)
        #expect(BuildContextFilter().filterComparisons(comparisons, metadata: metadata).count == 2)

        let slowFilter = BuildContextFilter(requiredTags: ["SLOW"])
        #expect(slowFilter.filterRuns(runs, metadata: metadata).map(\.id) == [runCI.id, runCLI.id])

        let andTagFilter = BuildContextFilter(requiredTags: ["slow", "nightly"])
        #expect(andTagFilter.filterRuns(runs, metadata: metadata).map(\.id) == [runCI.id])

        let unknownTriggerFilter = BuildContextFilter(trigger: .unknown)
        #expect(unknownTriggerFilter.filterRuns(runs, metadata: metadata).map(\.id) == [runUnknown.id])

        let fieldFilter = BuildContextFilter(customFieldKey: "variant", customFieldValue: "release")
        #expect(fieldFilter.filterRuns(runs, metadata: metadata).map(\.id) == [runCI.id])
        #expect(fieldFilter.filterComparisons(comparisons, metadata: metadata).count == 1)

        let searchFilter = BuildContextFilter(searchText: "local-check")
        #expect(searchFilter.filterRuns(runs, metadata: metadata).map(\.id) == [runCLI.id])

        let eitherSide = BuildContextFilter(requiredTags: ["slow"], matchBothSides: false)
        #expect(eitherSide.filterComparisons(comparisons, metadata: metadata).count == 2)

        let bothSides = BuildContextFilter(requiredTags: ["slow"], matchBothSides: true)
        #expect(bothSides.filterComparisons(comparisons, metadata: metadata).count == 1)
        #expect(bothSides.filterComparisons(comparisons, metadata: metadata).first?.baseline.id == runCI.id)
        #expect(bothSides.filterComparisons(comparisons, metadata: metadata).first?.candidate.id == runCLI.id)
    }
}
