import Foundation
import Testing
@testable import GradleLensCore

@Suite("ResolutionProfileTests")
struct ResolutionProfileTests {
    @Test("Mixed configuration-time and execution-time entries stay separated without double counting")
    func mixedPhasesAndNoDoubleCounting() {
        let profile = ResolutionProfile(
            coverage: .observed,
            source: "Unit fixture",
            entries: [
                ResolutionTimingEntry(configurationPath: ":eager:eagerRuntime", phase: .configuration, duration: 0.120, edgeCount: 2),
                ResolutionTimingEntry(configurationPath: ":lazy:lazyRuntime", phase: .execution, duration: 0.080, edgeCount: 2),
                ResolutionTimingEntry(configurationPath: ":app:compileClasspath", phase: .configuration, duration: 0.030, edgeCount: 4),
            ],
            configurationPhaseDuration: 0.500,
            taskExecutionPhaseDuration: 0.400
        )

        #expect(profile.configurationEntries.count == 2)
        #expect(profile.executionEntries.count == 1)
        #expect(profile.unknownPhaseEntries.isEmpty)
        #expect(profile.entries.first?.configurationPath == ":eager:eagerRuntime")
        #expect(abs(profile.configurationTimeTotal - 0.150) < 1e-9)
        #expect(abs(profile.executionTimeTotal - 0.080) < 1e-9)
        #expect(abs(profile.unknownPhaseTotal - 0.0) < 1e-9)
        #expect(abs(profile.totalMeasuredResolution - 0.230) < 1e-9)

        let rec = profile.reconciliation()
        #expect(rec.configurationPhaseDuration == 0.500)
        #expect(abs(rec.configurationResolutionDuration - 0.150) < 1e-9)
        #expect(abs((rec.nonResolutionConfigurationDuration ?? -1) - 0.350) < 1e-9)
        #expect(abs((rec.nonResolutionConfigurationDuration ?? 0) + rec.configurationResolutionDuration - 0.500) < 1e-9)
        #expect(!rec.configurationResolutionClamped)

        #expect(rec.taskExecutionPhaseDuration == 0.400)
        #expect(abs(rec.executionResolutionDuration - 0.080) < 1e-9)
        #expect(abs((rec.nonResolutionTaskExecutionDuration ?? -1) - 0.320) < 1e-9)
        #expect(!rec.executionResolutionClamped)

        // wallClockTotal strictly equals sum of parent phase envelopes (never adds resolution on top).
        #expect(abs((rec.wallClockTotal ?? -1) - 0.900) < 1e-9)
        #expect(rec.doubleCountingPreventedNote.contains("Neither is added on top"))
    }

    @Test("Parallel resolution exceeding parent envelope is clamped to avoid inflation")
    func parallelOverflowClamped() {
        let profile = ResolutionProfile(
            coverage: .observed,
            entries: [
                ResolutionTimingEntry(configurationPath: ":a:cp", phase: .configuration, duration: 0.300),
                ResolutionTimingEntry(configurationPath: ":b:cp", phase: .configuration, duration: 0.250),
            ]
        )

        let rec = profile.reconciliation(configurationEnvelope: 0.400, taskExecutionEnvelope: 0.200)
        #expect(rec.configurationResolutionClamped)
        #expect(abs(rec.rawConfigurationResolutionDuration - 0.550) < 1e-9)
        #expect(abs(rec.configurationResolutionDuration - 0.400) < 1e-9)
        #expect(abs((rec.nonResolutionConfigurationDuration ?? -1) - 0.0) < 1e-9)
        #expect(abs((rec.wallClockTotal ?? -1) - 0.600) < 1e-9)
    }

    @Test("HTML ProfileReport dependencyResolution maps honestly to unknown phase")
    func htmlProfileMapsToUnknownPhase() {
        let report = ProfileReport(
            sourcePath: "/tmp/profile.html",
            startedAt: Date(timeIntervalSince1970: 1_700_000_000),
            requestedTasks: [":app:assemble"],
            summary: ProfileSummary(
                totalBuildTime: 2.0,
                startup: 0.1,
                settingsAndBuildSrc: 0.2,
                loadingProjects: 0.1,
                configuringProjects: 0.6,
                artifactTransforms: 0.0,
                taskExecution: 1.0
            ),
            configuration: [],
            dependencyResolution: [
                NamedDuration(name: ":app:runtimeClasspath", duration: 0.25),
                NamedDuration(name: "All dependencies", duration: 0.35),
                NamedDuration(name: ":lib:compileClasspath", duration: 0.10),
            ],
            artifactTransforms: [],
            projectTotals: [],
            tasks: []
        )

        let profile = ResolutionProfileParser.from(profileReport: report)
        #expect(profile.coverage == .partial)
        #expect(profile.configurationEntries.isEmpty)
        #expect(profile.executionEntries.isEmpty)
        #expect(profile.unknownPhaseEntries.count == 2)
        #expect(profile.unknownPhaseEntries.first?.configurationPath == ":app:runtimeClasspath")
        #expect(abs(profile.unknownPhaseTotal - 0.35) < 1e-9)
        #expect(profile.configurationTimeTotal == 0)
        #expect(profile.executionTimeTotal == 0)

        let rec = profile.reconciliation()
        #expect(abs((rec.wallClockTotal ?? -1) - 1.6) < 1e-9)
        #expect(abs(rec.unknownPhaseResolutionDuration - 0.35) < 1e-9)
    }

    @Test("Missing graphs and graphs without durations yield missing coverage")
    func missingGraphsAndUndatedGraphs() {
        let nilProfile = ResolutionProfileParser.from(graphs: nil)
        #expect(nilProfile.coverage == .missing)
        #expect(nilProfile.entries.isEmpty)

        let undated = [
            ResolvedConfigurationGraph(configurationPath: ":app:runtimeClasspath", edges: [], phase: .configuration, duration: nil),
        ]
        let undatedProfile = ResolutionProfileParser.from(graphs: undated)
        #expect(undatedProfile.coverage == .missing)
        #expect(undatedProfile.entries.isEmpty)

        let emptyProfile = ResolutionProfileParser.from(graphs: [])
        #expect(emptyProfile.coverage == .empty)
        #expect(emptyProfile.entries.isEmpty)

        let partialGraphs = [
            ResolvedConfigurationGraph(configurationPath: ":app:runtimeClasspath", edges: [], phase: .execution, duration: 0.05),
            ResolvedConfigurationGraph(configurationPath: ":app:compileClasspath", edges: [], phase: .configuration, duration: nil),
        ]
        let partialProfile = ResolutionProfileParser.from(graphs: partialGraphs)
        #expect(partialProfile.coverage == .partial)
        #expect(partialProfile.entries.count == 1)
        #expect(partialProfile.executionEntries.count == 1)
    }

    @Test("JSON parser rejects unsupported schema and negative or non-finite durations")
    func jsonParserValidation() throws {
        let badSchema = Data(#"{"schemaVersion":99,"entries":[]}"#.utf8)
        #expect(throws: ResolutionProfileError.unsupportedSchemaVersion(99)) {
            _ = try ResolutionProfileParser.parse(jsonData: badSchema)
        }

        let negativeDuration = Data(#"{"schemaVersion":1,"entries":[{"configurationPath":":a:cp","phase":"configuration","duration":-0.1}]}"#.utf8)
        #expect(throws: ResolutionProfileError.invalidDuration(configurationPath: ":a:cp", value: -0.1)) {
            _ = try ResolutionProfileParser.parse(jsonData: negativeDuration)
        }

        let negativeEnvelope = Data(#"{"schemaVersion":1,"configurationPhaseDuration":-1.0,"entries":[]}"#.utf8)
        #expect(throws: ResolutionProfileError.invalidDurationField(field: "configurationPhaseDuration", value: -1.0)) {
            _ = try ResolutionProfileParser.parse(jsonData: negativeEnvelope)
        }

        let duplicatePhases = Data("""
        {
          "schemaVersion": 1,
          "entries": [
            {"configurationPath": ":app:cp", "phase": "configuration", "durationNs": 10000000, "edgeCount": 2},
            {"configurationPath": ":app:cp", "phase": "execution", "durationNs": 20000000, "edgeCount": 3}
          ]
        }
        """.utf8)
        let parsed = try ResolutionProfileParser.parse(jsonData: duplicatePhases)
        #expect(parsed.entries.count == 2)
        #expect(parsed.configurationEntries.count == 1)
        #expect(parsed.executionEntries.count == 1)
        #expect(parsed.entries.first?.phase == .execution)
    }

    @Test("Real Gradle 9 resolution profile lab", .enabled(if: ProcessInfo.processInfo.environment["GRADLELENS_RES_PROFILE_LAB"] != nil))
    func realGradleResolutionProfileLab() throws {
        guard let labPath = ProcessInfo.processInfo.environment["GRADLELENS_RES_PROFILE_LAB"] else {
            return
        }
        let outDir = URL(fileURLWithPath: labPath).appendingPathComponent("out")
        let jsonURL = outDir.appendingPathComponent("resolution-profile.json")
        let data = try Data(contentsOf: jsonURL)
        let profile = try ResolutionProfileParser.parse(jsonData: data)

        #expect(profile.coverage == .observed)
        #expect(profile.configurationEntries.count == 1)
        #expect(profile.executionEntries.count == 1)
        #expect(profile.unknownPhaseEntries.isEmpty)

        let eager = try #require(profile.configurationEntries.first)
        #expect(eager.configurationPath == ":eager-config:eagerRuntime")
        #expect(eager.modulePath == ":eager-config")
        #expect(eager.configurationName == "eagerRuntime")
        #expect(eager.phase == .configuration)
        #expect(eager.duration > 0)
        #expect((eager.edgeCount ?? 0) >= 1)

        let lazy = try #require(profile.executionEntries.first)
        #expect(lazy.configurationPath == ":lazy-exec:lazyRuntime")
        #expect(lazy.modulePath == ":lazy-exec")
        #expect(lazy.configurationName == "lazyRuntime")
        #expect(lazy.phase == .execution)
        #expect(lazy.duration > 0)
        #expect((lazy.edgeCount ?? 0) >= 1)

        // Verify unused configuration was never resolved.
        #expect(!profile.entries.contains { $0.configurationPath.contains("unusedRuntime") })

        // Verify reconciliation nests both resolutions inside their parent envelopes with zero double counting.
        let rec = profile.reconciliation()
        let configEnvelope = try #require(rec.configurationPhaseDuration)
        let taskEnvelope = try #require(rec.taskExecutionPhaseDuration)
        #expect(configEnvelope >= eager.duration)
        #expect(!rec.configurationResolutionClamped)
        let nonResConfig = try #require(rec.nonResolutionConfigurationDuration)
        #expect(abs((nonResConfig + rec.configurationResolutionDuration) - configEnvelope) < 1e-6)

        #expect(taskEnvelope >= lazy.duration)
        #expect(!rec.executionResolutionClamped)
        let nonResTask = try #require(rec.nonResolutionTaskExecutionDuration)
        #expect(abs((nonResTask + rec.executionResolutionDuration) - taskEnvelope) < 1e-6)

        let wallClock = try #require(rec.wallClockTotal)
        #expect(abs(wallClock - (configEnvelope + taskEnvelope)) < 1e-6)

        // Verify real Gradle 9 HTML --profile (when generated) maps honestly to .unknown phase.
        let htmlURL = outDir.appendingPathComponent("gradle-profile.html")
        if FileManager.default.fileExists(atPath: htmlURL.path) {
            let htmlReport = try ProfileReportParser().parse(fileAt: htmlURL)
            let htmlProfile = ResolutionProfileParser.from(profileReport: htmlReport)
            #expect(htmlProfile.configurationEntries.isEmpty)
            #expect(htmlProfile.executionEntries.isEmpty)
            #expect(htmlProfile.unknownPhaseEntries.count == htmlProfile.entries.count)
        }
    }
}
