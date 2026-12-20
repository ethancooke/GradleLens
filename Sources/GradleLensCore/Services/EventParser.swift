import Foundation

struct EventParser {
    private struct Header: Decodable { let schemaVersion: Int }
    private struct Client: Decodable {
        let startMs, endMs: Int64
        let exitCode: Int
        let rerun: Bool
        let flags: [String]?
        let workers: Int?
        let events: Events
    }
    private struct Events: Decodable {
        let schemaVersion: Int
        let id: UUID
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
    }
    private struct Row: Decodable {
        let path: String
        let startMs, endMs: Int64
        let result: TaskResult
        let incremental: Bool?
        let reasons: [String]
        let changedInputs: [String]?
    }

    func parse(_ data: Data, path: String, project: String) throws -> BuildDetail {
        let decoder = JSONDecoder()
        let version = try decoder.decode(Header.self, from: data).schemaVersion
        if version == 1 {
            let scan = try LocalScanParser().parse(data: data, sourcePath: path)
            var context = RunContext(basis: .legacy)
            context.schema = 1
            context.exclusions = scan.excludedTasks.sorted()
            context.failedTasks = scan.tasks.filter { $0.result == .failed }.map(\.path)
            let record = BuildRecord(
                projectID: project, startedAt: scan.startedAt, duration: scan.duration,
                outcome: scan.outcome, requestedTasks: scan.requestedTasks, gradleVersion: scan.gradleVersion,
                scanPath: path, gitBranch: scan.git?.branch, gitCommit: scan.git?.commit, context: context
            )
            return BuildDetail(record: record, report: CaptureMerge.report(profile: nil, scan: scan), scan: scan)
        }
        guard [2, 3].contains(version) else {
            throw GradleLensError.io("Unsupported capture schema \(version). Update GradleLens.")
        }
        let client = version == 3 ? try decoder.decode(Client.self, from: data) : nil
        let event = try client?.events ?? decoder.decode(Events.self, from: data)
        let first = event.tasks.map(\.startMs).min() ?? event.observedMs
        let last = event.tasks.map(\.endMs).max() ?? event.observedMs
        let start = client?.startMs ?? first
        let end = client?.endMs ?? last
        guard event.schemaVersion == 2, start > 0, end < 32_503_680_000_000,
              start <= first, first <= last, last <= event.observedMs, event.observedMs <= (client?.endMs ?? event.observedMs),
              (client?.workers ?? 1) > 0, event.tasks.count <= 100_000,
              event.tasks.allSatisfy({ $0.startMs <= $0.endMs && !$0.path.isEmpty }),
              Set(event.tasks.map(\.path)).count == event.tasks.count else {
            throw GradleLensError.io("Invalid task times, duplicate identities or inconsistent run bounds.")
        }
        let tasks = event.tasks.map { row in
            ProfileTask(path: row.path, duration: Double(row.endMs - row.startMs) / 1000,
                        result: row.result, startOffset: Double(row.startMs - start) / 1000,
                        reasons: row.reasons, incremental: row.incremental,
                        changedInputs: row.changedInputs?.prefix(16).filter(BuildTrace.safeName))
        }
        let basis: TimingBasis = client != nil ? .client : tasks.isEmpty ? .unavailable : .span
        var context = RunContext(basis: basis)
        context.schema = version
        context.directory = event.directory
        context.exclusions = event.exclusions.sorted()
        context.workers = client?.workers
        context.jdk = event.jdk
        context.flags = event.flags.filter { ["configuration cache", "options omitted"].contains($0) } + (client?.flags ?? [])
        if client?.rerun == true || tasks.contains(where: { $0.reasons.contains("Forced re-execution") }) {
            context.flags.append("rerun")
        }
        context.flags.sort()
        context.partial = event.partial || (tasks.isEmpty && event.outcome == .succeeded)
        context.failure = event.failure
        context.scriptFailed = event.scriptFailed
        context.exitCode = client?.exitCode
        context.workOutcome = event.outcome
        context.failedTasks = tasks.filter { $0.result == .failed }.map(\.path)
        let outcome: BuildOutcome
        if let client {
            outcome = client.exitCode == 0 ? .succeeded : .failed
            if event.outcome != outcome { context.partial = true }
        } else {
            outcome = event.outcome
        }
        if outcome == .succeeded && !context.failedTasks.isEmpty { context.partial = true }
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
            trace: BuildTrace(properties: event.projectProperties, scripts: event.scripts)
        )
        return BuildDetail(record: record, report: report)
    }
}
