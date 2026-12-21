import CryptoKit
import Foundation
import Testing
@testable import GradleLensCore

@Suite("Parallelism analysis")
struct ParallelismAnalysisTests {
    private func task(_ path: String, start: TimeInterval, duration: TimeInterval, result: TaskResult = .executed) -> ProfileTask {
        ProfileTask(path: path, duration: duration, result: result, startOffset: start)
    }

    private func makeScript(file: String = "build.gradle", contents: String = "tasks {}", markers: [BuildTrace.Marker]) -> BuildTrace.Script {
        let digest = Data(SHA256.hash(data: Data(contents.utf8))).base64EncodedString()
        return BuildTrace.Script(file: file, sha256: digest, markers: markers)
    }

    private func makeDetail(tasks: [ProfileTask], trace: BuildTrace? = nil, duration: TimeInterval? = nil) -> BuildDetail {
        let span = tasks.compactMap { t in t.startOffset.map { $0 + t.duration } }.max() ?? 0
        let total = duration ?? span
        let record = BuildRecord(
            projectID: "diagnosis",
            startedAt: Date(timeIntervalSince1970: 1_700_000_000),
            duration: total,
            outcome: .succeeded,
            requestedTasks: ["checkStore"],
            context: RunContext(basis: .span)
        )
        let summary = ProfileSummary(
            totalBuildTime: total,
            startup: 0,
            settingsAndBuildSrc: 0,
            loadingProjects: 0,
            configuringProjects: 0,
            artifactTransforms: 0,
            taskExecution: span
        )
        let report = ProfileReport(
            sourcePath: "",
            startedAt: record.startedAt,
            requestedTasks: record.requestedTasks,
            summary: summary,
            configuration: [],
            dependencyResolution: [],
            artifactTransforms: [],
            projectTotals: [],
            tasks: tasks,
            declaredOutcome: .succeeded,
            trace: trace
        )
        return BuildDetail(record: record, report: report)
    }

    @Test("Diagnosis scenario separates slower individual work from lost overlap and marks script rule clue")
    func diagnosisScenarioSeparatesBothCauses() {
        let baselineTasks = [
            task(":catalog:validateSection", start: 0.0, duration: 0.65),
            task(":checkout:validateSection", start: 0.0, duration: 0.65),
            task(":catalog:render", start: 0.65, duration: 0.30),
            task(":checkout:render", start: 0.65, duration: 0.30),
        ]
        let candidateTasks = [
            task(":catalog:validateSection", start: 0.0, duration: 0.65),
            task(":catalog:render", start: 0.65, duration: 0.30),
            task(":checkout:validateSection", start: 0.95, duration: 2.20),
            task(":checkout:render", start: 3.15, duration: 0.30),
        ]
        let trace = BuildTrace(
            properties: ["serialized"],
            scripts: [
                makeScript(
                    file: "build.gradle",
                    markers: [
                        BuildTrace.Marker(kind: "mustRunAfter", name: ":catalog:validateSection", line: 39)
                    ]
                )
            ]
        )

        let baseline = makeDetail(tasks: baselineTasks)
        let candidate = makeDetail(tasks: candidateTasks, trace: trace)
        let comparison = ParallelismComparison(baseline: baseline, candidate: candidate)

        #expect(comparison.driver == .bothSlowerWorkAndLostOverlap)
        #expect(abs(comparison.slowerIndividualWorkDelta - 1.55) < 1e-6)
        #expect(comparison.lostOverlapDelta > 0)
        #expect(abs(comparison.lostOverlapDelta - 0.95) < 1e-6)
        #expect(abs(comparison.gapDelta) < 1e-6)
        #expect(abs(comparison.spanDelta - (comparison.slowerIndividualWorkDelta + comparison.lostOverlapDelta + comparison.gapDelta)) < 1e-6)

        #expect(comparison.slowerTasks.first?.taskPath == ":checkout:validateSection")
        #expect(abs((comparison.slowerTasks.first?.delta ?? 0) - 1.55) < 1e-6)

        #expect(comparison.serializedPairs.count == 2)
        let validationPair = comparison.serializedPairs.first {
            $0.firstTask == ":catalog:validateSection" && $0.secondTask == ":checkout:validateSection"
        }
        #expect(validationPair != nil)
        #expect(abs((validationPair?.overlapInBaseline ?? 0) - 0.65) < 1e-6)
        #expect(validationPair?.overlapInCandidate == 0)
        #expect(validationPair?.orderingEdge?.provenance == .scriptRuleReference)
        #expect(validationPair?.orderingEdge?.kind == .mustRunAfter)
        #expect(validationPair?.orderingEdge?.sourceLocation == "build.gradle:39")

        #expect(comparison.graph?.isComplete == false)
        #expect(!comparison.criticalPath.isVerified)
        if case .unavailable(let reason) = comparison.criticalPath {
            #expect(reason.contains("complete task dependency graph"))
        } else {
            Issue.record("Expected critical path to be unavailable for incomplete script-hint graph")
        }
    }

    @Test("Diagnosis scenario attaches script clue when checkout render overlapped catalog validateSection")
    func diagnosisScriptClueOnRenderPair() {
        let baselineTasks = [
            task(":catalog:validateSection", start: 0.0, duration: 0.65),
            task(":checkout:render", start: 0.15, duration: 0.30),
        ]
        let candidateTasks = [
            task(":catalog:validateSection", start: 0.0, duration: 0.65),
            task(":checkout:render", start: 0.65, duration: 0.30),
        ]
        let trace = BuildTrace(
            properties: ["serialized"],
            scripts: [
                makeScript(
                    file: "build.gradle",
                    markers: [
                        BuildTrace.Marker(kind: "mustRunAfter", name: ":catalog:validateSection", line: 39)
                    ]
                )
            ]
        )
        let hints = ParallelismAnalysis.extractScriptOrderingHints(from: trace, tasks: candidateTasks)
        #expect(hints.count == 1)
        #expect(hints[0].provenance == .scriptRuleReference)
        #expect(hints[0].fromTask == ":catalog:validateSection")

        let comparison = ParallelismComparison(
            baseline: makeDetail(tasks: baselineTasks),
            candidate: makeDetail(tasks: candidateTasks, trace: trace)
        )
        #expect(comparison.driver == .lostOverlapOnly)
        #expect(comparison.serializedPairs.count == 1)
        #expect(comparison.serializedPairs[0].firstTask == ":catalog:validateSection")
        #expect(comparison.serializedPairs[0].secondTask == ":checkout:render")
        #expect(comparison.serializedPairs[0].orderingEdge?.provenance == .scriptRuleReference)
        #expect(!comparison.criticalPath.isVerified)
    }

    @Test("Pure slower work vs pure serialization classify distinctly")
    func pureSlowerWorkVsPureSerialization() {
        let base = [
            task(":a:compile", start: 0.0, duration: 1.0),
            task(":b:compile", start: 0.0, duration: 1.0),
        ]
        let slowerOnly = [
            task(":a:compile", start: 0.0, duration: 2.0),
            task(":b:compile", start: 0.0, duration: 2.0),
        ]
        let slowerComparison = ParallelismComparison(baseline: base, candidate: slowerOnly)
        #expect(slowerComparison.driver == .slowerWorkOnly)
        #expect(abs(slowerComparison.slowerIndividualWorkDelta - 2.0) < 1e-6)
        #expect(slowerComparison.lostOverlapDelta < 0)
        #expect(slowerComparison.serializedPairs.isEmpty)

        let serializedOnly = [
            task(":a:compile", start: 0.0, duration: 1.0),
            task(":b:compile", start: 1.0, duration: 1.0),
        ]
        let serialComparison = ParallelismComparison(baseline: base, candidate: serializedOnly)
        #expect(serialComparison.driver == .lostOverlapOnly)
        #expect(abs(serialComparison.slowerIndividualWorkDelta) < 1e-6)
        #expect(abs(serialComparison.lostOverlapDelta - 1.0) < 1e-6)
        #expect(serialComparison.serializedPairs.count == 1)
        #expect(serialComparison.serializedPairs[0].orderingEdge == nil)

        let unchanged = ParallelismComparison(baseline: base, candidate: base)
        #expect(unchanged.driver == .noRegression)
        #expect(unchanged.baseline.peakConcurrency == 2)
        #expect(abs(unchanged.baseline.averageConcurrency - 2.0) < 1e-6)
        #expect(abs(unchanged.baseline.overlapWork - 1.0) < 1e-6)
    }

    @Test("Critical path completeness gate enforces verified complete acyclic DAG")
    func criticalPathCompletenessGate() {
        let tasks = [
            task(":core:compile", start: 0.0, duration: 0.5),
            task(":api:compile", start: 0.5, duration: 0.4),
            task(":impl:compile", start: 0.5, duration: 1.2),
            task(":app:link", start: 1.7, duration: 0.6),
        ]

        let missingGraphResult = ParallelismAnalysis.criticalPath(tasks: tasks, graph: nil)
        #expect(!missingGraphResult.isVerified)

        let incompleteEdges = [
            TaskOrderingEdge(fromTask: ":core:compile", toTask: ":impl:compile", kind: .dependsOn, provenance: .verifiedTaskGraph),
            TaskOrderingEdge(fromTask: ":impl:compile", toTask: ":app:link", kind: .dependsOn, provenance: .verifiedTaskGraph),
        ]
        let incompleteGraph = TaskDependencyGraph(edges: incompleteEdges, isComplete: false)
        #expect(!ParallelismAnalysis.criticalPath(tasks: tasks, graph: incompleteGraph).isVerified)

        let scriptHintGraph = TaskDependencyGraph(
            edges: [
                TaskOrderingEdge(fromTask: ":core:compile", toTask: ":impl:compile", kind: .mustRunAfter, provenance: .scriptRuleReference),
                TaskOrderingEdge(fromTask: ":impl:compile", toTask: ":app:link", kind: .dependsOn, provenance: .scriptRuleReference),
            ],
            isComplete: true
        )
        #expect(!ParallelismAnalysis.criticalPath(tasks: tasks, graph: scriptHintGraph).isVerified)

        let verifiedGraph = TaskDependencyGraph(
            edges: [
                TaskOrderingEdge(fromTask: ":core:compile", toTask: ":api:compile", kind: .dependsOn, provenance: .verifiedTaskGraph),
                TaskOrderingEdge(fromTask: ":core:compile", toTask: ":impl:compile", kind: .dependsOn, provenance: .verifiedTaskGraph),
                TaskOrderingEdge(fromTask: ":api:compile", toTask: ":app:link", kind: .dependsOn, provenance: .verifiedTaskGraph),
                TaskOrderingEdge(fromTask: ":impl:compile", toTask: ":app:link", kind: .dependsOn, provenance: .verifiedTaskGraph),
            ],
            isComplete: true
        )
        let verifiedResult = ParallelismAnalysis.criticalPath(tasks: tasks, graph: verifiedGraph)
        if case .verified(let pathTasks, let totalDuration, let pathEdges) = verifiedResult {
            #expect(pathTasks == [":core:compile", ":impl:compile", ":app:link"])
            #expect(abs(totalDuration - 2.3) < 1e-6)
            #expect(pathEdges.count == 2)
        } else {
            Issue.record("Expected verified critical path for complete acyclic DAG")
        }

        let cyclicGraph = TaskDependencyGraph(
            edges: [
                TaskOrderingEdge(fromTask: ":core:compile", toTask: ":impl:compile", kind: .dependsOn, provenance: .verifiedTaskGraph),
                TaskOrderingEdge(fromTask: ":impl:compile", toTask: ":core:compile", kind: .mustRunAfter, provenance: .verifiedTaskGraph),
            ],
            isComplete: true
        )
        let cyclicResult = ParallelismAnalysis.criticalPath(tasks: tasks, graph: cyclicGraph)
        if case .unavailable(let reason) = cyclicResult {
            #expect(reason.contains("cycle"))
        } else {
            Issue.record("Expected unavailable critical path for cyclic graph")
        }
    }

    @Test("Sweep-line slices track peak and average concurrency without counting touching tasks as overlapping")
    func sweepLineTouchingIntervals() {
        let tasks = [
            task(":a", start: 0.0, duration: 1.0),
            task(":b", start: 1.0, duration: 1.0),
            task(":c", start: 0.5, duration: 1.0),
        ]
        let profile = ConcurrencyProfile(tasks: tasks)
        #expect(profile.slices.count == 4)
        #expect(profile.slices.map(\.concurrency) == [1, 2, 2, 1])
        #expect(profile.peakConcurrency == 2)
        #expect(abs(profile.work - 3.0) < 1e-6)
        #expect(abs(profile.busy - 2.0) < 1e-6)
        #expect(abs(profile.span - 2.0) < 1e-6)
        #expect(abs(profile.overlapWork - 1.0) < 1e-6)
        #expect(abs(profile.averageConcurrency - 1.5) < 1e-6)
    }

    @Test("Verified edge takes precedence over script rule clue for serialized pair")
    func verifiedEdgePrecedence() {
        let baseline = [
            task(":a", start: 0.0, duration: 0.5),
            task(":b", start: 0.0, duration: 0.5),
        ]
        let candidate = [
            task(":a", start: 0.0, duration: 0.5),
            task(":b", start: 0.5, duration: 0.5),
        ]
        let graph = TaskDependencyGraph(
            edges: [
                TaskOrderingEdge(fromTask: ":a", toTask: "", kind: .mustRunAfter, provenance: .scriptRuleReference),
                TaskOrderingEdge(fromTask: ":a", toTask: ":b", kind: .dependsOn, provenance: .verifiedTaskGraph),
            ],
            isComplete: false
        )
        let comparison = ParallelismComparison(baseline: baseline, candidate: candidate, graph: graph)
        #expect(comparison.serializedPairs.count == 1)
        #expect(comparison.serializedPairs[0].orderingEdge?.provenance == .verifiedTaskGraph)
        #expect(comparison.serializedPairs[0].orderingEdge?.kind == .dependsOn)
        #expect(!comparison.criticalPath.isVerified)
    }
}
