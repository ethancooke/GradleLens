import CryptoKit
import Foundation
import Testing
@testable import GradleLensCore

@Suite("Reuse explanations")
struct ReuseExplanationTests {
    private func record(
        _ index: Int,
        duration: TimeInterval,
        project: String = "diagnosis",
        tasks: [String] = ["checkStore"]
    ) -> BuildRecord {
        var context = RunContext(basis: .client)
        context.schema = 3
        context.jdk = "21.0.10"
        return BuildRecord(
            projectID: project,
            startedAt: Date(timeIntervalSince1970: Double(index) * 1000),
            duration: duration,
            outcome: .succeeded,
            requestedTasks: tasks,
            gradleVersion: "9.8.2",
            gitBranch: "main",
            context: context
        )
    }

    private func script(
        _ name: String = "build.gradle",
        _ text: String = "build script",
        markers: [BuildTrace.Marker]
    ) -> BuildTrace.Script {
        BuildTrace.Script(
            file: name,
            sha256: Data(SHA256.hash(data: Data(text.utf8))).base64EncodedString(),
            markers: markers
        )
    }

    private func detail(
        _ run: BuildRecord,
        tasks: [ProfileTask],
        trace: BuildTrace? = nil
    ) -> BuildDetail {
        let summary = ProfileSummary(
            totalBuildTime: run.duration,
            startup: 0,
            settingsAndBuildSrc: 0,
            loadingProjects: 0,
            configuringProjects: 0,
            artifactTransforms: 0,
            taskExecution: run.duration
        )
        return BuildDetail(
            record: run,
            report: ProfileReport(
                sourcePath: "",
                startedAt: run.startedAt,
                requestedTasks: run.requestedTasks,
                summary: summary,
                configuration: [],
                dependencyResolution: [],
                artifactTransforms: [],
                projectTotals: [],
                tasks: tasks,
                trace: trace
            )
        )
    }

    @Test("Preserves previous and current outcomes, reasons, and changed inputs for reuse flips")
    func upToDateAndFromCacheFlips() throws {
        let baseline = detail(
            record(1, duration: 2.0),
            tasks: [
                ProfileTask(path: ":catalog:render", duration: 0.01, result: .upToDate, startOffset: 0.0, reasons: ["Up to date"]),
                ProfileTask(path: ":checkout:render", duration: 0.02, result: .fromCache, startOffset: 0.01, reasons: ["Restored from cache"]),
                ProfileTask(path: ":shared:stay", duration: 0.01, result: .upToDate, startOffset: 0.03),
            ]
        )
        let candidate = detail(
            record(2, duration: 3.5),
            tasks: [
                ProfileTask(path: ":catalog:render", duration: 0.4, result: .executed, startOffset: 0.0, reasons: ["Input changed"], changedInputs: ["edition"]),
                ProfileTask(path: ":checkout:render", duration: 0.5, result: .executed, startOffset: 0.4, reasons: ["Input changed"], changedInputs: ["edition"]),
                ProfileTask(path: ":shared:stay", duration: 0.01, result: .upToDate, startOffset: 0.9),
            ]
        )

        let comparison = BuildComparator().compare(baseline: baseline, candidate: candidate)
        try #require(comparison.cacheFlips.count == 2)

        let catalog = try #require(comparison.cacheFlips.first { $0.path == ":catalog:render" })
        #expect(catalog.baselineResult == .upToDate)
        #expect(catalog.candidateResult == .executed)
        #expect(catalog.baselineReasons == ["Up to date"])
        #expect(catalog.reasons == ["Input changed"])
        #expect(catalog.changedInputs == ["edition"])
        let catalogExplanation = try #require(catalog.reuseExplanation)
        #expect(catalogExplanation.isReuseLoss)
        #expect(catalogExplanation.transitionLabel == "UP-TO-DATE → Executed")
        #expect(catalogExplanation.reasonSummary == "Input changed")
        #expect(catalogExplanation.inputSummary.contains("edition"))
        #expect(catalogExplanation.summary.contains("UP-TO-DATE → Executed"))
        #expect(catalogExplanation.summary.contains("Input changed"))
        #expect(catalogExplanation.summary.contains("edition"))

        let checkout = try #require(comparison.cacheFlips.first { $0.path == ":checkout:render" })
        #expect(checkout.baselineResult == .fromCache)
        #expect(checkout.candidateResult == .executed)
        #expect(checkout.baselineReasons == ["Restored from cache"])
        let checkoutExplanation = try #require(checkout.reuseExplanation)
        #expect(checkoutExplanation.isReuseLoss)
        #expect(checkoutExplanation.transitionLabel == "FROM-CACHE → Executed")
        #expect(checkoutExplanation.reasonSummary == "Input changed")
        #expect(checkoutExplanation.changedInputs == ["edition"])

        let unchanged = try #require(comparison.sharedTaskDeltas.first { $0.path == ":shared:stay" })
        #expect(!unchanged.cacheFlipped)
        #expect(unchanged.reuseExplanation == nil)
    }

    @Test("Distinguishes reported task input edition from coinciding -Pserialized option in Diagnosis scenario")
    func diagnosisDistinguishesReportedInputFromCoincidingOption() throws {
        let scriptMarker = script(markers: [
            BuildTrace.Marker(kind: "hasProperty", name: "serialized", line: 12),
            BuildTrace.Marker(kind: "mustRunAfter", name: ":catalog:validateSection", line: 13),
            BuildTrace.Marker(kind: "findProperty", name: "edition", line: 20),
        ])
        let baseTrace = BuildTrace(properties: ["edition"], scripts: [scriptMarker])
        let slowTrace = BuildTrace(properties: ["edition", "serialized"], scripts: [scriptMarker])

        let baselineDetails: [BuildDetail] = (0..<7).map { index in
            detail(
                record(index, duration: 1.0),
                tasks: [
                    ProfileTask(path: ":catalog:validateSection", duration: 0.65, result: .executed, startOffset: 0.0, changedInputs: []),
                    ProfileTask(path: ":checkout:validateSection", duration: 0.65, result: .executed, startOffset: 0.0, changedInputs: []),
                    ProfileTask(path: ":catalog:render", duration: 0.01, result: .upToDate, startOffset: 0.66, changedInputs: []),
                    ProfileTask(path: ":checkout:render", duration: 0.01, result: .upToDate, startOffset: 0.66, changedInputs: []),
                ],
                trace: baseTrace
            )
        }
        let slowDetails: [BuildDetail] = (7..<10).map { index in
            detail(
                record(index, duration: 4.0),
                tasks: [
                    ProfileTask(path: ":catalog:validateSection", duration: 0.65, result: .executed, startOffset: 0.0, changedInputs: []),
                    ProfileTask(path: ":checkout:validateSection", duration: 2.2, result: .executed, startOffset: 0.65, changedInputs: []),
                    ProfileTask(path: ":catalog:render", duration: 0.45, result: .executed, startOffset: 2.85, reasons: ["Input changed"], changedInputs: ["edition"]),
                    ProfileTask(path: ":checkout:render", duration: 0.45, result: .executed, startOffset: 2.85, reasons: ["Input changed"], changedInputs: ["edition"]),
                ],
                trace: slowTrace
            )
        }
        let all = baselineDetails + slowDetails
        let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.record.id, $0) })
        let current = try #require(slowDetails.last)

        let insights = try #require(BuildInsights.analyze(current, history: all.map(\.record)) { row in
            byID[row.id]!
        })
        #expect(insights.sustained && insights.slow)
        #expect(insights.baseline.count == 7)

        let inputFinding = try #require(insights.traceFindings.first { $0.kind == .input })
        #expect(inputFinding.role == .reportedInput)
        #expect(inputFinding.attribution == .reportedTaskInput)
        #expect(inputFinding.isReportedByGradle)
        #expect(inputFinding.name.contains("edition"))
        #expect(inputFinding.tasks == [":catalog:render", ":checkout:render"])

        let optionFinding = try #require(insights.traceFindings.first { $0.kind == .supplied })
        #expect(optionFinding.name == "-Pserialized")
        #expect(optionFinding.role == .coincidingOption)
        #expect(optionFinding.attribution == .coincidingNotReported)
        #expect(!optionFinding.isReportedByGradle)
        #expect(optionFinding.frequency == "Present in 3/3 slow runs and 0/7 baseline runs")
        #expect(optionFinding.attributionSummary.contains("Not reported by Gradle"))

        let reran = insights.findings.filter { $0.kind == .reran }
        try #require(reran.count == 2)
        for finding in reran {
            #expect(finding.previousOutcome == .upToDate)
            #expect(finding.currentOutcome == .executed)
            #expect(finding.reasons == ["Input changed"])
            #expect(finding.changedInputs == ["edition"])
            #expect(finding.evidence.contains("UP-TO-DATE → Executed"))
            #expect(finding.evidence.contains("Input changed"))
            #expect(finding.evidence.contains("edition"))
        }

        let reuseFinding = try #require(insights.findings.first { $0.kind == .reuse })
        #expect(reuseFinding.changedInputs == ["edition"])
        #expect(reuseFinding.evidence.contains("edition"))

        let typical = try #require(insights.representative.flatMap { byID[$0.id] })
        let comparison = BuildComparator().compare(baseline: typical, candidate: current)
        #expect(comparison.cacheFlips.count == 2)
        #expect(comparison.cacheFlips.allSatisfy { $0.changedInputs == ["edition"] })
        #expect(comparison.traceFindings.first { $0.name == "-Pserialized" }?.attribution == .coincidingNotReported)
        #expect(comparison.traceFindings.first { $0.kind == .input }?.attribution == .reportedTaskInput)
    }

    @Test("Control cases stay honest when reuse is unchanged, reasons are missing, or trace data is absent")
    func unchangedAndMissingEvidence() throws {
        let baseline = detail(
            record(1, duration: 1.0),
            tasks: [
                ProfileTask(path: ":a:render", duration: 0.01, result: .fromCache),
                ProfileTask(path: ":b:render", duration: 0.01, result: .upToDate),
            ],
            trace: nil
        )
        let sameReuse = detail(
            record(2, duration: 1.0),
            tasks: [
                ProfileTask(path: ":a:render", duration: 0.01, result: .fromCache),
                ProfileTask(path: ":b:render", duration: 0.01, result: .upToDate),
            ],
            trace: nil
        )
        let noFlip = BuildComparator().compare(baseline: baseline, candidate: sameReuse)
        #expect(noFlip.cacheFlips.isEmpty)
        #expect(noFlip.traceFindings.isEmpty)

        let opaqueLoss = detail(
            record(3, duration: 2.0),
            tasks: [
                ProfileTask(path: ":a:render", duration: 0.5, result: .executed, reasons: [], changedInputs: nil),
                ProfileTask(path: ":b:render", duration: 0.01, result: .upToDate, reasons: [], changedInputs: nil),
            ],
            trace: nil
        )
        let lossDiff = BuildComparator().compare(baseline: baseline, candidate: opaqueLoss)
        #expect(lossDiff.traceFindings.isEmpty)
        try #require(lossDiff.cacheFlips.count == 1)
        let flip = lossDiff.cacheFlips[0]
        #expect(flip.changedInputs.isEmpty)
        #expect(flip.reasons.isEmpty)
        let explanation = try #require(flip.reuseExplanation)
        #expect(explanation.transitionLabel == "FROM-CACHE → Executed")
        #expect(explanation.reasonSummary == "No execution reason reported by Gradle")
        #expect(explanation.inputSummary == "No specific changed input reported")
        #expect(!explanation.summary.contains("edition"))
        #expect(!explanation.summary.contains("-P"))

        let traceNoInputsBefore = detail(
            record(4, duration: 1.0),
            tasks: [ProfileTask(path: ":a:render", duration: 0.01, result: .upToDate, changedInputs: nil)],
            trace: BuildTrace(properties: [], scripts: [])
        )
        let traceNoInputsAfter = detail(
            record(5, duration: 2.0),
            tasks: [ProfileTask(path: ":a:render", duration: 0.5, result: .executed, changedInputs: nil)],
            trace: BuildTrace(properties: ["serialized"], scripts: [])
        )
        let unavailableDiff = BuildComparator().compare(baseline: traceNoInputsBefore, candidate: traceNoInputsAfter)
        let option = try #require(unavailableDiff.traceFindings.first { $0.name == "-Pserialized" })
        #expect(option.role == .coincidingOption)
        #expect(option.attribution == .coincidingInputNamesUnavailable)
        #expect(option.attributionSummary.contains("not recorded"))
    }
}
