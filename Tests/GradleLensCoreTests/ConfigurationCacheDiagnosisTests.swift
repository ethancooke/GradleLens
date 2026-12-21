import Foundation
import Testing
@testable import GradleLensCore

@Suite("Configuration cache diagnosis")
struct ConfigurationCacheDiagnosisTests {
    private let invalidatedPrefix = "Calculating task graph as configuration cache cannot be reused because "
    private let noEntryPrefix = "Calculating task graph as no cached configuration is available for tasks: "

    private func makeRecord(flags: [String]) -> BuildRecord {
        var context = RunContext(basis: .client)
        context.flags = flags
        return BuildRecord(
            projectID: "proj-1",
            startedAt: Date(timeIntervalSince1970: 1_700_000_000),
            duration: 1.5,
            outcome: .succeeded,
            requestedTasks: ["checkTask"],
            gradleVersion: "9.8.2",
            context: context
        )
    }

    @Test func classifiesAllStatesAndNeverFalselyClaimsReuseFromFlags() {
        let enabledRecord = makeRecord(flags: ["configuration cache"])
        let enabled = ConfigurationCacheDiagnosis.from(record: enabledRecord)
        #expect(enabled.state == .enabled)
        #expect(enabled.invalidationReason == nil)
        #expect(enabled.evidenceSource == .runFlags)
        #expect(enabled.coverage == .partial)

        let disabledRecord = makeRecord(flags: ["no configuration cache"])
        let disabled = ConfigurationCacheDiagnosis.from(record: disabledRecord)
        #expect(disabled.state == .disabled)
        #expect(disabled.invalidationReason == nil)
        #expect(disabled.evidenceSource == .runFlags)
        #expect(disabled.coverage == .disabled)

        let conflictingFlags = ConfigurationCacheDiagnosis.from(
            record: makeRecord(flags: ["configuration cache", "no configuration cache"])
        )
        #expect(conflictingFlags.state == .unknown)
        #expect(conflictingFlags.invalidationReason == nil)
        #expect(conflictingFlags.evidenceSource == .runFlags)
        #expect(conflictingFlags.coverage == .partial)

        let unknown = ConfigurationCacheDiagnosis.from(record: makeRecord(flags: []))
        #expect(unknown.state == .unknown)
        #expect(unknown.invalidationReason == nil)
        #expect(unknown.evidenceSource == .none)
        #expect(unknown.coverage == .missing)

        let reusedLog = """
        Reusing configuration cache.
        BUILD SUCCESSFUL in 312ms
        Configuration cache entry reused.
        """
        let reused = ConfigurationCacheDiagnosis.from(consoleText: reusedLog)
        #expect(reused.state == .reused)
        #expect(reused.invalidationReason == nil)
        #expect(reused.evidenceSource == .consoleLog)
        #expect(reused.coverage == .observed)
        #expect(reused.lineNumbers == [1, 3])

        let headerOnlyReused = ConfigurationCacheDiagnosis.from(consoleText: "Reusing configuration cache.\nBUILD SUCCESSFUL")
        #expect(headerOnlyReused.state == .reused)
        #expect(headerOnlyReused.invalidationReason == nil)
        #expect(headerOnlyReused.coverage == .partial)
        #expect(headerOnlyReused.lineNumbers == [1])

        let firstStore = ConfigurationCacheDiagnosis.from(
            consoleText: "\(noEntryPrefix):app:check\nBUILD SUCCESSFUL\nConfiguration cache entry stored.\n"
        )
        #expect(firstStore.state == .stored)
        #expect(firstStore.invalidationReason == nil)
        #expect(firstStore.evidenceSource == .consoleLog)
        #expect(firstStore.coverage == .observed)
        #expect(firstStore.lineNumbers == [1, 3])

        let storedOnly = ConfigurationCacheDiagnosis.from(consoleText: "Configuration cache entry stored.\n")
        #expect(storedOnly.state == .stored)
        #expect(storedOnly.invalidationReason == nil)
        #expect(storedOnly.coverage == .observed)

        let invalidated = ConfigurationCacheDiagnosis.from(
            consoleText: "\(invalidatedPrefix)Gradle property 'mode' has changed.\nBUILD SUCCESSFUL\nConfiguration cache entry stored.\n"
        )
        #expect(invalidated.state == .invalidated)
        #expect(invalidated.invalidationReason == .gradlePropertyChanged)
        #expect(invalidated.hasRecordedInvalidationReason)
        #expect(invalidated.coverage == .observed)
        #expect(invalidated.lineNumbers == [1, 3])

        let invalidatedWithoutStore = ConfigurationCacheDiagnosis.from(
            consoleText: "\(invalidatedPrefix)file '/tmp/build.gradle' has changed.\nBUILD FAILED\n"
        )
        #expect(invalidatedWithoutStore.state == .invalidated)
        #expect(invalidatedWithoutStore.invalidationReason == .fileChanged)
        #expect(invalidatedWithoutStore.coverage == .partial)

        let noEntryWithoutStore = ConfigurationCacheDiagnosis.from(
            consoleText: "\(noEntryPrefix)checkTask\nBUILD FAILED\n"
        )
        #expect(noEntryWithoutStore.state == .enabled)
        #expect(noEntryWithoutStore.invalidationReason == nil)
        #expect(noEntryWithoutStore.coverage == .partial)
    }

    @Test func classifiesEveryInvalidationReasonAndRedactsSecretsAndPaths() throws {
        let secret = "SUPER_SECRET_TOKEN_42A9"
        let secretPath = "/Users/private-dev/secrets/\(secret)/local.properties"
        let cases: [(String, ConfigurationCacheInvalidationReason)] = [
            ("file '\(secretPath)' has changed.", .fileChanged),
            ("file-system entry '\(secretPath)' has been created.", .fileSystemEntryChanged),
            ("the set of files in directory '\(secretPath)' has changed.", .fileSystemEntryChanged),
            ("Gradle property '\(secret)' has changed.", .gradlePropertyChanged),
            ("value of Gradle property '\(secret)' has changed.", .gradlePropertyChanged),
            ("system property '\(secret)' has changed.", .systemPropertyChanged),
            ("environment variable '\(secret)' has changed.", .environmentVariableChanged),
            ("build logic classpath has changed because '\(secretPath)' changed.", .buildLogicChanged),
            ("init script '\(secretPath)' has been added.", .buildLogicChanged),
            ("the set of tasks has changed for '\(secret)'.", .taskSetChanged),
            ("an internal detail mentioning \(secret) at \(secretPath).", .otherRecordedReason),
        ]

        let encoder = JSONEncoder()
        var seenReasons = Set<ConfigurationCacheInvalidationReason>()

        for (detail, expectedReason) in cases {
            let log = "\u{1B}[33m\(invalidatedPrefix)\(detail)\u{1B}[0m\r\nConfiguration cache entry stored.\r\n"
            let diagnosis = ConfigurationCacheDiagnosis.from(consoleText: log)
            #expect(diagnosis.state == .invalidated)
            #expect(diagnosis.invalidationReason == expectedReason)
            #expect(diagnosis.coverage == .observed)
            #expect(diagnosis.lineNumbers == [1, 2])
            seenReasons.insert(expectedReason)

            let json = try String(decoding: encoder.encode(diagnosis), as: UTF8.self)
            #expect(!json.contains(secret))
            #expect(!json.contains(secretPath))
            #expect(!json.contains("/Users/"))
            #expect(!diagnosis.explanation.contains(secret))
            #expect(!diagnosis.explanation.contains(secretPath))

            let decoded = try JSONDecoder().decode(ConfigurationCacheDiagnosis.self, from: Data(json.utf8))
            #expect(decoded == diagnosis)
        }

        #expect(seenReasons == Set(ConfigurationCacheInvalidationReason.allCases))
    }

    @Test func handlesConflictingVerdictsAndFallsBackToRecordWhenConsoleSilent() {
        let conflictingLogs = [
            "Reusing configuration cache.\nConfiguration cache entry stored.\n",
            "Configuration cache entry reused.\nConfiguration cache entry stored.\n",
            "\(noEntryPrefix)checkTask\nConfiguration cache entry reused.\n",
            "\(invalidatedPrefix)Gradle property 'a' has changed.\nConfiguration cache entry reused.\n",
            "\(noEntryPrefix)checkTask\n\(invalidatedPrefix)file 'build.gradle' has changed.\nConfiguration cache entry stored.\n",
            "\(invalidatedPrefix)Gradle property 'a' has changed.\n\(invalidatedPrefix)file 'build.gradle' has changed.\nConfiguration cache entry stored.\n",
        ]

        for log in conflictingLogs {
            let diagnosis = ConfigurationCacheDiagnosis.from(consoleText: log)
            #expect(diagnosis.state == .unknown)
            #expect(diagnosis.invalidationReason == nil)
            #expect(diagnosis.evidenceSource == .consoleLog)
            #expect(diagnosis.coverage == .partial)
        }

        let silentLog = "> Task :checkTask\nBUILD SUCCESSFUL in 400ms\n"
        let withDisabled = ConfigurationCacheDiagnosis.from(
            consoleText: silentLog,
            record: makeRecord(flags: ["no configuration cache"])
        )
        #expect(withDisabled.state == .disabled)
        #expect(withDisabled.evidenceSource == .runFlags)
        #expect(withDisabled.coverage == .disabled)

        let withEnabled = ConfigurationCacheDiagnosis.from(
            consoleText: silentLog,
            record: makeRecord(flags: ["configuration cache"])
        )
        #expect(withEnabled.state == .enabled)
        #expect(withEnabled.evidenceSource == .runFlags)
        #expect(withEnabled.coverage == .partial)

        let withoutRecord = ConfigurationCacheDiagnosis.from(consoleText: silentLog)
        #expect(withoutRecord.state == .unknown)
        #expect(withoutRecord.evidenceSource == .none)
        #expect(withoutRecord.coverage == .missing)
    }

    @Test func enforcesInvariantAndComparesSequencesHonestly() {
        let normalized = ConfigurationCacheDiagnosis(
            state: .reused,
            invalidationReason: .gradlePropertyChanged,
            evidenceSource: .consoleLog,
            coverage: .observed,
            lineNumbers: [3, 1, 3, 0, -2],
            explanation: "Reused."
        )
        #expect(normalized.invalidationReason == nil)
        #expect(!normalized.hasRecordedInvalidationReason)
        #expect(normalized.lineNumbers == [1, 3])

        let stored = ConfigurationCacheDiagnosis(
            state: .stored,
            evidenceSource: .consoleLog,
            coverage: .observed,
            explanation: "Stored."
        )
        let invalidated = ConfigurationCacheDiagnosis(
            state: .invalidated,
            invalidationReason: .gradlePropertyChanged,
            evidenceSource: .consoleLog,
            coverage: .observed,
            explanation: "Invalidated."
        )
        let enabled = ConfigurationCacheDiagnosis.from(record: makeRecord(flags: ["configuration cache"]))
        let disabled = ConfigurationCacheDiagnosis.from(record: makeRecord(flags: ["no configuration cache"]))

        let toInvalidated = ConfigurationCacheSequenceComparison(baseline: normalized, candidate: invalidated)
        #expect(toInvalidated.transition == .becameInvalidated)
        #expect(toInvalidated.summary.contains(ConfigurationCacheInvalidationReason.gradlePropertyChanged.rawValue))

        let toReused = ConfigurationCacheSequenceComparison(baseline: stored, candidate: normalized)
        #expect(toReused.transition == .becameReused)

        let stayedReused = ConfigurationCacheSequenceComparison(baseline: normalized, candidate: normalized)
        #expect(stayedReused.transition == .stayedReused)

        let unconfirmed = ConfigurationCacheSequenceComparison(baseline: enabled, candidate: enabled)
        #expect(unconfirmed.transition == .verdictUnconfirmed)
        #expect(unconfirmed.summary.contains("could not be confirmed"))

        let withDisabled = ConfigurationCacheSequenceComparison(baseline: normalized, candidate: disabled)
        #expect(withDisabled.transition == .disabledOrUnknown)
    }
}

@Suite(
    "Gradle 9 configuration-cache diagnosis lab",
    .enabled(if: ProcessInfo.processInfo.environment["GRADLELENS_CC_DIAGNOSIS_LAB"] != nil)
)
struct ConfigurationCacheLabTests {
    @Test func realGradleConfigCacheLab() throws {
        let labPath = try #require(ProcessInfo.processInfo.environment["GRADLELENS_CC_DIAGNOSIS_LAB"])
        let logsURL = URL(filePath: labPath).appendingPathComponent("logs")

        func readLog(_ name: String) throws -> String {
            try String(contentsOf: logsURL.appendingPathComponent("\(name).log"), encoding: .utf8)
        }

        let firstStore = ConfigurationCacheDiagnosis.from(consoleText: try readLog("first-store"))
        #expect(firstStore.state == .stored)
        #expect(firstStore.invalidationReason == nil)
        #expect(firstStore.evidenceSource == .consoleLog)
        #expect(firstStore.coverage == .observed)

        let secondReuse = ConfigurationCacheDiagnosis.from(consoleText: try readLog("second-reuse"))
        #expect(secondReuse.state == .reused)
        #expect(secondReuse.invalidationReason == nil)
        #expect(secondReuse.evidenceSource == .consoleLog)
        #expect(secondReuse.coverage == .observed)

        let taskInputReuse = ConfigurationCacheDiagnosis.from(consoleText: try readLog("task-input-still-reuses"))
        #expect(taskInputReuse.state == .reused)
        #expect(taskInputReuse.invalidationReason == nil)
        #expect(taskInputReuse.evidenceSource == .consoleLog)
        #expect(taskInputReuse.coverage == .observed)

        let invalidated = ConfigurationCacheDiagnosis.from(consoleText: try readLog("config-property-invalidates"))
        #expect(invalidated.state == .invalidated)
        #expect(invalidated.invalidationReason == .gradlePropertyChanged)
        #expect(invalidated.evidenceSource == .consoleLog)
        #expect(invalidated.coverage == .observed)

        let invalidatedJSON = try String(decoding: JSONEncoder().encode(invalidated), as: UTF8.self)
        for forbidden in ["beta", "alpha", "mode", "secretToken", "SEEDED_SECRET_VALUE_9F3A", labPath] {
            #expect(!invalidatedJSON.contains(forbidden))
            #expect(!invalidated.explanation.contains(forbidden))
        }

        let disabledLog = try readLog("disabled-no-cc")
        let disabledPlain = ConfigurationCacheDiagnosis.from(consoleText: disabledLog)
        #expect(disabledPlain.state == .unknown)
        #expect(disabledPlain.invalidationReason == nil)
        #expect(disabledPlain.evidenceSource == .none)
        #expect(disabledPlain.coverage == .missing)

        var context = RunContext(basis: .client)
        context.flags = ["no configuration cache"]
        let disabledRecord = BuildRecord(
            projectID: "cc-lab",
            startedAt: Date(timeIntervalSince1970: 1_700_000_000),
            duration: 0.4,
            outcome: .succeeded,
            requestedTasks: ["checkTask"],
            gradleVersion: "9.8.2",
            context: context
        )
        let disabledWithFlag = ConfigurationCacheDiagnosis.from(consoleText: disabledLog, record: disabledRecord)
        #expect(disabledWithFlag.state == .disabled)
        #expect(disabledWithFlag.invalidationReason == nil)
        #expect(disabledWithFlag.evidenceSource == .runFlags)
        #expect(disabledWithFlag.coverage == .disabled)

        let warmComparison = ConfigurationCacheSequenceComparison(baseline: firstStore, candidate: secondReuse)
        #expect(warmComparison.transition == .becameReused)

        let invalidationComparison = ConfigurationCacheSequenceComparison(baseline: taskInputReuse, candidate: invalidated)
        #expect(invalidationComparison.transition == .becameInvalidated)
        #expect(invalidationComparison.summary.contains(ConfigurationCacheInvalidationReason.gradlePropertyChanged.rawValue))
    }
}
