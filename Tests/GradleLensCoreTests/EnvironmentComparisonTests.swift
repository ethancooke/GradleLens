import Foundation
import Testing
@testable import GradleLensCore

@Suite("Environment comparison")
struct EnvironmentComparisonTests {
    private let comparator = EnvironmentComparator()

    private func baselineSnapshot() -> EnvironmentSnapshot {
        EnvironmentSnapshot(
            osName: "macOS",
            osVersion: "15.2",
            architecture: "arm64",
            gradleVersion: "8.10.2",
            jdkVersion: "21.0.4",
            maxHeapBytes: 4 * 1024 * 1024 * 1024,
            initialHeapBytes: 512 * 1024 * 1024,
            maxWorkers: 8,
            parallel: true,
            buildCacheEnabled: true,
            configurationCacheEnabled: false,
            daemonReused: true,
            daemonAgeSeconds: 120
        )
    }

    @Test("Changing one allowlisted field at a time isolates exactly that difference")
    func singleFieldChanges() {
        let base = baselineSnapshot()
        let mutations: [(EnvironmentField, (inout EnvironmentSnapshot) -> Void)] = [
            (.osName, { $0.osName = "Linux" }),
            (.osVersion, { $0.osVersion = "15.3" }),
            (.architecture, { $0.architecture = "x86_64" }),
            (.gradleVersion, { $0.gradleVersion = "8.11" }),
            (.jdkVersion, { $0.jdkVersion = "17.0.12" }),
            (.maxHeapBytes, { $0.maxHeapBytes = 2 * 1024 * 1024 * 1024 }),
            (.initialHeapBytes, { $0.initialHeapBytes = 1024 * 1024 * 1024 }),
            (.maxWorkers, { $0.maxWorkers = 4 }),
            (.parallel, { $0.parallel = false }),
            (.buildCacheEnabled, { $0.buildCacheEnabled = false }),
            (.configurationCacheEnabled, { $0.configurationCacheEnabled = true }),
            (.daemonReused, { $0.daemonReused = false }),
            (.daemonAgeSeconds, { $0.daemonAgeSeconds = 600 })
        ]

        #expect(mutations.count == EnvironmentField.allCases.count)
        for (expectedField, mutate) in mutations {
            var candidate = base
            mutate(&candidate)
            let result = comparator.compare(baseline: base, candidate: candidate)
            #expect(result.hasConfirmedDifferences)
            #expect(result.differences.map(\.field) == [expectedField])
            #expect(result.unchanged.count == EnvironmentField.allCases.count - 1)
            #expect(result.partiallyObserved.isEmpty)
            #expect(result.unobservedFields.isEmpty)
            #expect(result.coverageSummary == "13 of 13 environment fields observed in both runs")
        }
    }

    @Test("Identical environments produce no differences")
    func identicalEnvironments() {
        let snapshot = baselineSnapshot()
        let result = comparator.compare(baseline: snapshot, candidate: snapshot)
        #expect(!result.hasConfirmedDifferences)
        #expect(result.differences.isEmpty)
        #expect(result.unchanged.count == EnvironmentField.allCases.count)
        #expect(result.partiallyObserved.isEmpty)
        #expect(result.unobservedFields.isEmpty)
        #expect(result.coverageSummary == "13 of 13 environment fields observed in both runs")
    }

    @Test("Missing and partial observations never appear as confirmed differences")
    func missingAndPartialObservations() {
        let baseline = EnvironmentSnapshot(
            gradleVersion: "8.10.2",
            jdkVersion: "21.0.4",
            maxWorkers: 8
        )
        let candidate = EnvironmentSnapshot(
            gradleVersion: "8.10.2",
            maxWorkers: 8,
            buildCacheEnabled: true
        )

        let result = comparator.compare(baseline: baseline, candidate: candidate)
        #expect(!result.hasConfirmedDifferences)
        #expect(result.differences.isEmpty)
        #expect(result.unchanged.map(\.field) == [.gradleVersion, .maxWorkers])
        #expect(result.observedInBothCount == 2)
        #expect(result.coverageSummary == "2 of 13 environment fields observed in both runs")

        let partial = Dictionary(uniqueKeysWithValues: result.partiallyObserved.map { ($0.field, $0.status) })
        #expect(partial == [
            .jdkVersion: .unobservedOnCandidate,
            .buildCacheEnabled: .unobservedOnBaseline
        ])
        #expect(result.unobservedFields.contains(.osName))
        #expect(result.unobservedFields.contains(.maxHeapBytes))
        #expect(result.unobservedFields.contains(.daemonAgeSeconds))
        #expect(result.unobservedFields.count == 9)
    }

    @Test("JVM heap parser extracts only numeric Xms/Xmx and excludes secrets and raw arguments")
    func privacyAndHeapExtraction() throws {
        let jvmArgs = [
            "-Xmx4g",
            "-Xms512m",
            "-Dapi.token=SUPER_SECRET_123",
            "-Djavax.net.ssl.keyStorePassword=hunter2",
            "-Dhttp.proxyUser=alice",
            "-javaagent:/secret/agent.jar",
            "-XX:+HeapDumpOnOutOfMemoryError",
            "AWS_SECRET_ACCESS_KEY=xyz"
        ]
        let parsed = EnvironmentSnapshot.parseAllowlistedJVMHeap(arguments: jvmArgs)
        let expectedMax: Int64 = 4 * 1024 * 1024 * 1024
        let expectedInitial: Int64 = 512 * 1024 * 1024
        #expect(parsed.maxBytes == expectedMax)
        #expect(parsed.initialBytes == expectedInitial)

        let snapshot = EnvironmentSnapshot(
            osName: "macOS",
            architecture: "arm64",
            maxHeapBytes: parsed.maxBytes,
            initialHeapBytes: parsed.initialBytes
        )
        let data = try JSONEncoder().encode(snapshot)
        let json = String(decoding: data, as: UTF8.self)
        for forbidden in ["SUPER_SECRET_123", "hunter2", "alice", "api.token", "javaagent", "-D", "HeapDump", "AWS_SECRET"] {
            #expect(!json.contains(forbidden))
        }

        // Verify exact binary heap display formatting.
        #expect(EnvironmentField.maxHeapBytes.formattedValue(in: snapshot) == "4 GB")
        #expect(EnvironmentField.initialHeapBytes.formattedValue(in: snapshot) == "512 MB")
        let mbHeap = EnvironmentSnapshot(maxHeapBytes: 2048 * 1024 * 1024)
        #expect(EnvironmentField.maxHeapBytes.formattedValue(in: mbHeap) == "2 GB")
        let oddMBHeap = EnvironmentSnapshot(maxHeapBytes: 1536 * 1024 * 1024)
        #expect(EnvironmentField.maxHeapBytes.formattedValue(in: oddMBHeap) == "1536 MB")
    }

    @Test("Sanitization drops invalid, overflowing, and non-allowlisted inputs including during JSON decoding")
    func sanitizationDropsUnsafeValues() throws {
        let hostileHeap = EnvironmentSnapshot.parseAllowlistedJVMHeap(arguments: [
            "-Xmx999999999999999g",
            "-Xms-512m",
            "-Xmx4g; -Dsecret=1",
            "-Xms0m"
        ])
        #expect(hostileHeap.maxBytes == nil)
        #expect(hostileHeap.initialBytes == nil)

        let sanitized = EnvironmentSnapshot(
            osName: "macOS -Dsecret=1",
            osVersion: "15.2\nsecret=abc",
            architecture: "mips64",
            gradleVersion: "8.10 --init-script /tmp/x",
            jdkVersion: "21 -javaagent:/tmp/a.jar",
            maxHeapBytes: -1024,
            initialHeapBytes: 0,
            maxWorkers: 0,
            daemonAgeSeconds: .nan
        )
        #expect(sanitized.osName == nil)
        #expect(sanitized.osVersion == nil)
        #expect(sanitized.architecture == nil)
        #expect(sanitized.gradleVersion == nil)
        #expect(sanitized.jdkVersion == nil)
        #expect(sanitized.maxHeapBytes == nil)
        #expect(sanitized.initialHeapBytes == nil)
        #expect(sanitized.maxWorkers == nil)
        #expect(sanitized.daemonAgeSeconds == nil)

        let rawJSON = Data("""
        {
          "osName": "Linux",
          "osVersion": "6.8.0",
          "architecture": "aarch64",
          "gradleVersion": "8.10 -Dtoken=leak",
          "jdkVersion": "21.0.4+7",
          "maxHeapBytes": 2147483648,
          "daemonAgeSeconds": -5,
          "rawJvmArgs": ["-Dsecret=value"]
        }
        """.utf8)
        let decoded = try JSONDecoder().decode(EnvironmentSnapshot.self, from: rawJSON)
        #expect(decoded.osName == "Linux")
        #expect(decoded.osVersion == "6.8.0")
        #expect(decoded.architecture == "aarch64")
        #expect(decoded.gradleVersion == nil)
        #expect(decoded.jdkVersion == "21.0.4+7")
        #expect(decoded.maxHeapBytes == 2_147_483_648)
        #expect(decoded.daemonAgeSeconds == nil)
        let reencoded = String(decoding: try JSONEncoder().encode(decoded), as: UTF8.self)
        #expect(!reencoded.contains("leak"))
        #expect(!reencoded.contains("rawJvmArgs"))
        #expect(!reencoded.contains("secret"))
    }

    @Test("EnvironmentSnapshot.from(record:) derives only observed BuildRecord fields")
    func derivesFromBuildRecordHonestly() {
        var context = RunContext(basis: .client)
        context.jdk = "21.0.5"
        context.workers = 6
        context.flags = ["build cache", "configuration cache", "parallel"]
        let record = BuildRecord(
            projectID: "demo",
            startedAt: Date(timeIntervalSince1970: 1_700_000_000),
            duration: 12.4,
            outcome: .succeeded,
            requestedTasks: ["build"],
            gradleVersion: "8.11.1",
            context: context
        )

        let snapshot = EnvironmentSnapshot.from(record: record)
        #expect(snapshot.gradleVersion == "8.11.1")
        #expect(snapshot.jdkVersion == "21.0.5")
        #expect(snapshot.maxWorkers == 6)
        #expect(snapshot.parallel == true)
        #expect(snapshot.buildCacheEnabled == true)
        #expect(snapshot.configurationCacheEnabled == true)

        #expect(snapshot.osName == nil)
        #expect(snapshot.osVersion == nil)
        #expect(snapshot.architecture == nil)
        #expect(snapshot.maxHeapBytes == nil)
        #expect(snapshot.initialHeapBytes == nil)
        #expect(snapshot.daemonReused == nil)
        #expect(snapshot.daemonAgeSeconds == nil)

        var disabledContext = RunContext(basis: .client)
        disabledContext.flags = ["no build cache", "no parallel"]
        let disabledRecord = BuildRecord(
            projectID: "demo",
            startedAt: Date(timeIntervalSince1970: 1_700_000_100),
            duration: 18.0,
            outcome: .succeeded,
            requestedTasks: ["build"],
            gradleVersion: "8.11.1",
            context: disabledContext
        )
        let disabledSnapshot = EnvironmentSnapshot.from(record: disabledRecord)
        #expect(disabledSnapshot.parallel == false)
        #expect(disabledSnapshot.buildCacheEnabled == false)
        #expect(disabledSnapshot.configurationCacheEnabled == nil)

        let diff = comparator.compare(baseline: record, candidate: disabledRecord)
        #expect(diff.differences.map(\.field) == [.parallel, .buildCacheEnabled])
        #expect(diff.partiallyObserved.map(\.field).contains(.jdkVersion))
        #expect(diff.partiallyObserved.map(\.field).contains(.maxWorkers))
        #expect(diff.partiallyObserved.map(\.field).contains(.configurationCacheEnabled))
    }
}
