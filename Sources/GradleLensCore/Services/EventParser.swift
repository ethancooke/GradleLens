import Foundation

struct EventParser {
    private struct Header: Decodable { let schemaVersion: Int }
    private struct ClientHeader: Decodable { let events: Header }
    private struct Client: Decodable {
        let session: UUID?
        let startMs, endMs: Int64
        let exitCode: Int
        let rerun: Bool
        let flags: [String]?
        let workers: Int?
        let events: Events
    }
    private struct Events: Decodable {
        let schemaVersion: Int
        let collectorVersion: String?
        let id: UUID
        let session: UUID?
        let observedMs: Int64
        let outcome: BuildOutcome
        let failure, branch, commit: String?
        let requests, exclusions, flags: [String]
        let directory, gradle, jdk: String
        let partial: Bool
        let scriptFailed: Bool?
        let projectProperties: [String]?
        let scripts: [BuildTrace.Script]?
        let tasks: [Row]
        let tests: [TestRow]?
        let testsPartial: Bool?
        let dependencyCaptureEnabled: Bool?
        let dependencyGraphs: [DependencyGraphRow]?
        let dependenciesPartial: Bool?
    }
    private struct DependencyGraphRow: Decodable {
        let configuration: String
        let phase: String?
        let edges: [DependencyEdgeRow]
    }
    private struct DependencyEdgeRow: Decodable {
        let from: String
        let requested: String
        let selected: String?
        let conflict: Bool?
        let unresolved: Bool?
        let selectionReasons: [String]?
    }
    private static let maxDependencyGraphs = 256
    private static let maxDependencyEdges = 20_000
    private static let maxDependencyFieldLength = 1_024
    private static let allowedSelectionReasons: Set<String> = [
        "Conflict resolution",
        "Forced",
        "Selected by rule",
        "Constraint",
        "Requested",
    ]
    private struct TestRow: Decodable {
        let task: String
        let suite: String?
        let className: String?
        let name: String
        let attempt: Int
        let result: String
        let startMs: Int64
        let endMs: Int64
        let failures: Int
    }
    private struct Row: Decodable {
        let path: String
        let startMs, endMs: Int64
        let result: TaskResult
        let incremental: Bool?
        let reasons: [String]
        let changedInputs: [String]?
        let cacheEligibility: CacheEligibility?
        let cacheEligibilityReason: String?
    }

    func parse(_ data: Data, path: String, project: String) throws -> BuildDetail {
        let decoder = JSONDecoder()
        let version: Int
        do {
            version = try decoder.decode(Header.self, from: data).schemaVersion
        } catch {
            throw GradleLensError.io("Missing or invalid capture schema version.")
        }
        if version == ReportContract.legacySchemaVersion {
            let scan = try LocalScanParser().parse(data: data, sourcePath: path)
            var context = RunContext(basis: .legacy)
            context.schema = ReportContract.legacySchemaVersion
            context.source = .legacyScan
            context.exclusions = scan.excludedTasks.sorted()
            context.failedTasks = scan.tasks.filter { $0.result == .failed }.map(\.path)
            context.coverage = EvidenceCoverage(
                clientTiming: .missing,
                tasks: scan.tasks.isEmpty ? .empty : .observed,
                trace: .missing
            )
            let record = BuildRecord(
                projectID: project, startedAt: scan.startedAt, duration: scan.duration,
                outcome: scan.outcome, requestedTasks: scan.requestedTasks, gradleVersion: scan.gradleVersion,
                scanPath: path, gitBranch: scan.git?.branch, gitCommit: scan.git?.commit, context: context
            )
            return BuildDetail(record: record, report: CaptureMerge.report(profile: nil, scan: scan), scan: scan)
        }
        guard version == ReportContract.workSchemaVersion || version == ReportContract.clientSchemaVersion else {
            throw GradleLensError.io("Unsupported capture schema \(version). Supported versions: 1–3. Update GradleLens.")
        }
        if version == ReportContract.clientSchemaVersion {
            let nested: Int
            do {
                nested = try decoder.decode(ClientHeader.self, from: data).events.schemaVersion
            } catch {
                throw GradleLensError.io("Missing or invalid nested capture schema version.")
            }
            guard nested == ReportContract.workSchemaVersion else {
                throw GradleLensError.io(
                    "Unsupported nested capture schema \(nested) inside schema 3 report. Update GradleLens."
                )
            }
        }
        let client = version == ReportContract.clientSchemaVersion ? try decoder.decode(Client.self, from: data) : nil
        let event = try client?.events ?? decoder.decode(Events.self, from: data)
        if let client {
            if client.session != nil || event.session != nil {
                guard let clientSession = client.session,
                      let eventSession = event.session,
                      clientSession == eventSession else {
                    throw GradleLensError.io("Launcher session identity mismatch.")
                }
            }
        } else if event.session != nil {
            throw GradleLensError.io("Unexpected launcher session in standalone capture report.")
        }
        if let collectorVersion = event.collectorVersion, !ReportContract.validCollectorVersion(collectorVersion) {
            throw GradleLensError.io("Invalid collector version in capture report.")
        }
        let first = event.tasks.map(\.startMs).min() ?? event.observedMs
        let last = event.tasks.map(\.endMs).max() ?? event.observedMs
        let start = client?.startMs ?? first
        let end = client?.endMs ?? last
        guard event.schemaVersion == ReportContract.workSchemaVersion, start > 0, end < 32_503_680_000_000,
              start <= first, first <= last, last <= event.observedMs, event.observedMs <= (client?.endMs ?? event.observedMs),
              (client?.workers ?? 1) > 0, event.tasks.count <= 100_000,
              event.tasks.allSatisfy({ $0.startMs <= $0.endMs && !$0.path.isEmpty }),
              Set(event.tasks.map(\.path)).count == event.tasks.count else {
            throw GradleLensError.io("Invalid task times, duplicate identities or inconsistent run bounds.")
        }
        if let testRows = event.tests {
            guard testRows.count <= 20_000,
                  testRows.allSatisfy({
                      !$0.task.isEmpty && !$0.name.isEmpty && $0.attempt >= 1
                          && $0.startMs >= 0 && $0.endMs < 32_503_680_000_000
                          && $0.startMs <= $0.endMs && $0.failures >= 0
                  }) else {
                throw GradleLensError.io("Invalid test execution records in capture report.")
            }
        }
        if let graphRows = event.dependencyGraphs {
            let totalEdges = graphRows.reduce(0) { $0 + $1.edges.count }
            guard graphRows.count <= Self.maxDependencyGraphs,
                  totalEdges <= Self.maxDependencyEdges,
                  graphRows.allSatisfy({ graph in
                      !graph.configuration.isEmpty
                          && graph.configuration.count <= Self.maxDependencyFieldLength
                          && graph.edges.allSatisfy { edge in
                              !edge.from.isEmpty
                                  && edge.from.count <= Self.maxDependencyFieldLength
                                  && !edge.requested.isEmpty
                                  && edge.requested.count <= Self.maxDependencyFieldLength
                                  && (edge.selected?.count ?? 0) <= Self.maxDependencyFieldLength
                          }
                  }) else {
                throw GradleLensError.io("Invalid dependency graph records in capture report.")
            }
        }
        let tasks = event.tasks.map { row in
            let eligibility: CacheEligibility?
            let eligibilityReason: String?
            if row.result == .fromCache {
                eligibility = .cacheable
                eligibilityReason = CacheEligibility.sanitizedReason(row.cacheEligibilityReason)
                    ?? "Restored from build cache"
            } else {
                eligibility = row.cacheEligibility
                eligibilityReason = CacheEligibility.sanitizedReason(row.cacheEligibilityReason)
            }
            return ProfileTask(path: row.path, duration: Double(row.endMs - row.startMs) / 1000,
                               result: row.result, startOffset: Double(row.startMs - start) / 1000,
                               reasons: row.reasons, incremental: row.incremental,
                               changedInputs: row.changedInputs?.prefix(16).filter(BuildTrace.safeName),
                               cacheEligibility: eligibility,
                               cacheEligibilityReason: eligibilityReason)
        }
        let trace = BuildTrace(properties: event.projectProperties, scripts: event.scripts)
        let basis: TimingBasis = client != nil ? .client : tasks.isEmpty ? .unavailable : .span
        var context = RunContext(basis: basis)
        context.schema = version
        context.source = client != nil ? .launcher : .automatic
        context.collectorVersion = event.collectorVersion
        context.directory = event.directory
        context.exclusions = event.exclusions.sorted()
        context.workers = client?.workers
        context.jdk = event.jdk
        context.flags = event.flags.filter { ["configuration cache", "options omitted"].contains($0) } + (client?.flags ?? [])
        if client?.rerun == true || tasks.contains(where: { $0.reasons.contains("Forced re-execution") }) {
            context.flags.append("rerun")
        }
        context.flags.sort()
        let emptySucceededWork = !context.flags.contains("dry run") && tasks.isEmpty && event.outcome == .succeeded
        context.partial = event.partial || emptySucceededWork
        context.failure = event.failure
        context.scriptFailed = event.scriptFailed
        context.exitCode = client?.exitCode
        context.workOutcome = event.outcome
        context.failedTasks = tasks.filter { $0.result == .failed }.map(\.path)
        let outcome: BuildOutcome
        let clientOutcomeConflict: Bool
        if let client {
            outcome = client.exitCode == 0 ? .succeeded : .failed
            clientOutcomeConflict = event.outcome != outcome
            if clientOutcomeConflict { context.partial = true }
        } else {
            outcome = event.outcome
            clientOutcomeConflict = false
        }
        let failedTaskConflict = outcome == .succeeded && !context.failedTasks.isEmpty
        if failedTaskConflict { context.partial = true }
        let clientCoverage: EvidenceState = client != nil ? (clientOutcomeConflict ? .partial : .observed) : .missing
        let taskCoverage: EvidenceState
        if event.partial || emptySucceededWork || failedTaskConflict {
            taskCoverage = .partial
        } else if tasks.isEmpty {
            taskCoverage = .empty
        } else {
            taskCoverage = .observed
        }
        let traceCoverage: EvidenceState
        if let trace {
            traceCoverage = (trace.properties.isEmpty && trace.scripts.isEmpty) ? .empty : .observed
        } else if event.projectProperties != nil || event.scripts != nil {
            traceCoverage = .partial
        } else {
            traceCoverage = .disabled
        }
        let testExecutions: [TestAttemptRecord]? = event.tests?.map { row in
            let outcome: TestAttemptOutcome
            switch row.result.lowercased() {
            case "passed", "success": outcome = .passed
            case "failed", "failure": outcome = .failed
            case "skipped": outcome = .skipped
            default: outcome = .unknown
            }
            let className = row.className ?? ""
            let suiteName = (row.suite?.isEmpty == false ? row.suite : nil) ?? className
            let duration = Double(row.endMs - row.startMs) / 1000
            let startOffset: TimeInterval? = row.startMs > 0 ? Double(row.startMs - start) / 1000 : nil
            // The 0.5.1 retryConfirmed flag only reflected task configuration.
            let retryEvidence: TestRetryEvidence = row.attempt > 1 ? .ambiguous : .none
            return TestAttemptRecord(
                taskPath: row.task,
                suiteName: suiteName,
                className: className,
                testName: row.name,
                attempt: row.attempt,
                outcome: outcome,
                duration: duration,
                startOffset: startOffset,
                failureCount: row.failures,
                retryEvidence: retryEvidence
            )
        }
        let testsCoverage: EvidenceState
        if let testExecutions {
            if event.partial || event.testsPartial == true {
                testsCoverage = .partial
            } else if testExecutions.isEmpty {
                testsCoverage = .empty
            } else {
                testsCoverage = .observed
            }
        } else if event.testsPartial == true {
            testsCoverage = .partial
        } else {
            testsCoverage = .missing
        }
        let dependencyGraphs: [ResolvedConfigurationGraph]? = event.dependencyGraphs?.map { row in
            let phase: ResolutionPhase
            switch row.phase?.lowercased() {
            case "configuration": phase = .configuration
            case "execution": phase = .execution
            default: phase = .unknown
            }
            let edges = row.edges.map { edge in
                let reasons = (edge.selectionReasons ?? []).filter { Self.allowedSelectionReasons.contains($0) }
                let unresolved = (edge.unresolved ?? false) || edge.selected == nil
                return DependencyEdge(
                    from: edge.from,
                    requested: edge.requested,
                    selected: edge.selected,
                    conflict: edge.conflict ?? false,
                    unresolved: unresolved,
                    selectionReasons: reasons
                )
            }
            return ResolvedConfigurationGraph(
                configurationPath: row.configuration,
                edges: edges,
                phase: phase
            )
        }
        let dependenciesCoverage: EvidenceState
        if event.dependenciesPartial == true || event.partial {
            dependenciesCoverage = .partial
        } else if let dependencyGraphs {
            let totalEdges = dependencyGraphs.reduce(0) { $0 + $1.edges.count }
            dependenciesCoverage = totalEdges == 0 ? .empty : .observed
        } else if event.dependencyCaptureEnabled == false {
            dependenciesCoverage = .disabled
        } else {
            dependenciesCoverage = .missing
        }
        context.coverage = EvidenceCoverage(
            clientTiming: clientCoverage,
            tasks: taskCoverage,
            trace: traceCoverage,
            tests: testsCoverage,
            dependencies: dependenciesCoverage
        )
        let record = BuildRecord(
            id: event.id, projectID: project, startedAt: Date(timeIntervalSince1970: Double(start) / 1000),
            duration: Double(end - start) / 1000, outcome: outcome,
            requestedTasks: event.requests, gradleVersion: event.gradle, scanPath: path,
            gitBranch: event.branch, gitCommit: event.commit, context: context
        )
        let report = ProfileReport(
            sourcePath: path, startedAt: record.startedAt, requestedTasks: event.requests,
            summary: ProfileSummary(totalBuildTime: record.duration, startup: 0, settingsAndBuildSrc: 0,
                                    loadingProjects: 0, configuringProjects: 0, artifactTransforms: 0,
                                    taskExecution: 0, available: []),
            configuration: [], dependencyResolution: [], artifactTransforms: [], projectTotals: [],
            tasks: tasks, declaredOutcome: outcome,
            trace: trace,
            testExecutions: testExecutions,
            dependencyGraphs: dependencyGraphs
        )
        return BuildDetail(record: record, report: report)
    }
}
