import Foundation

public enum TrendSample {
    public static let projectID = "/GradleLens-Simulated/Storefront"
    public static let command = ":app:assembleDebug"

    public static func makeHistory(now: Date = .now, days: Int = 21, calendar: Calendar = .current) async throws -> BuildHistoryStore {
        let store = try BuildHistoryStore.inMemory()
        try await store.populateTrends(now: now, days: days, calendar: calendar)
        return store
    }
}

extension BuildHistoryStore {
    fileprivate func populateTrends(now: Date, days: Int, calendar: Calendar) throws {
        let project = GradleProject(rootPath: TrendSample.projectID, name: "Storefront · Simulated",
                                    lastOpenedAt: now, source: .manual)
        try upsertProject(project)
        let commands = [TrendSample.command, ":app:testDebugUnitTest", "clean build", ":app:bundleRelease"]
        let today = calendar.startOfDay(for: now)
        var seed: UInt64 = 437
        func noise() -> Double {
            seed = seed &* 6364136223846793005 &+ 1
            return Double(seed >> 32) / Double(UInt32.max)
        }
        for day in 0..<days {
            guard let start = calendar.date(byAdding: .day, value: day - days, to: today) else { continue }
            let regression = (8...13).contains(day)
            for slot in 0..<192 {
                try Task.checkCancellation()
                var kind = slot % 12
                if slot / 12 < 10, slot % 47 != 0, slot % 31 != 0 {
                    if day % 3 == 0 && kind == 4 { kind = 5 }
                    else if day % 3 == 1 && kind == 5 { kind = 4 }
                }
                let group = kind == 1 ? 3 : kind == 3 ? 2 : kind == 5 || kind == 7 ? 1 : 0
                let requests = commands[group].split(separator: " ").map(String.init)
                let date = start.addingTimeInterval(Double(6 * 3600 + slot * 270))
                let profile = group == 3
                let branch = slot % 24 == 2 ? "feature/cart" : "main"
                let failure = !profile && (slot % 47 == 0 || (regression && slot % 31 == 0))
                let outcome: BuildOutcome = profile ? .unknown : failure ? .failed : .succeeded
                let factor = [1.0, 1.6, 2.8, 2.1][group]
                let wave = 1 + sin(Double(day) * 0.9) * 0.08
                let slow = slot == 12 || slot == 144
                let outlier = slow ? (day >= 16 ? 38.0 : 12.0) : 0
                let startOffset = 1.9 + noise() * 1.1 + (regression ? 2.7 : 0)
                var tasks: [ProfileTask] = []
                func emit(_ path: String, at offset: Double, seconds: Double, state: TaskResult) -> Double {
                    let duration = (seconds * 1000).rounded() / 1000
                    tasks.append(ProfileTask(path: path, duration: duration, result: state,
                        startOffset: profile ? nil : offset,
                        reasons: state == .executed && !profile ? ["Input changed"] : []))
                    return offset + duration
                }
                let compile = (5.0 + 3.3 * noise()) * wave * factor + outlier + (regression ? 6.5 : 0)
                if !profile {
                    let paths = [":core:processResources", ":ui:generateAssets", ":app:generateBuildConfig",
                                 ":ui:mergeResources", ":core:compileJava", ":app:processManifest"]
                    for (index, path) in paths.prefix(3 + (slot + day) % 4).enumerated() {
                        let chance = (slot * 19 + index * 37 + day * 23) % 101
                        let state: TaskResult = group == 2 || chance < (regression ? 75 : 20)
                            ? .executed : chance < 57 ? .fromCache : .upToDate
                        let seconds = (state == .executed ? 0.85 : state == .fromCache ? 0.23 : 0.035)
                            * (1 + Double((slot + index + day) % 13) / 10)
                        _ = emit(path, at: startOffset + Double(index) * 0.38, seconds: seconds, state: state)
                    }
                }
                let firstEnd = emit(":core:compileKotlin", at: startOffset, seconds: compile, state: .executed)
                let draw = noise()
                let result: TaskResult = group == 2 || draw < (regression ? 0.81 : 0.24)
                    ? .executed : draw < 0.62 ? .fromCache : .upToDate
                let otherEnd = emit(":ui:compileKotlin", at: startOffset + 0.13,
                                    seconds: result == .executed ? (4 + noise() * 6) * factor : result == .fromCache ? 0.45 : 0.04,
                                    state: result)
                let merged = emit(":app:mergeResources", at: max(firstEnd, otherEnd) + 0.15 + noise() * 0.5,
                                  seconds: (1.8 + noise() * 2.5) * factor, state: .executed)
                let last = emit(group == 2 ? ":app:check" : commands[group], at: merged + 0.03,
                                seconds: (failure ? 0.75 : 2.4 + noise() * 2.2) * factor,
                                state: failure ? .failed : .executed)
                let elapsed = last + 0.4 + noise() * 0.6
                var context = RunContext(basis: profile ? .profile : .client)
                if !profile {
                    context.jdk = "21.0.10"
                    context.flags = ["build cache", "configuration cache", "parallel"]
                    context.workers = 6
                    context.workOutcome = outcome
                    context.exitCode = failure ? 1 : 0
                    if failure {
                        context.failedTasks = [tasks.last?.path ?? ""]
                        context.failure = "Simulated task failure"
                    }
                }
                let row = BuildRecord(projectID: project.id, startedAt: date, duration: elapsed,
                                      outcome: outcome, requestedTasks: requests, gradleVersion: "9.8.2",
                                      gitBranch: profile ? nil : branch, context: context)
                let summary = ProfileSummary(totalBuildTime: elapsed, startup: 0.35, settingsAndBuildSrc: 0.3,
                                             loadingProjects: 0.15, configuringProjects: startOffset - 0.8,
                                             artifactTransforms: 0.18, taskExecution: last - startOffset,
                                             available: profile ? nil : [])
                let report = ProfileReport(sourcePath: "", startedAt: date, requestedTasks: requests,
                                           summary: summary, configuration: [], dependencyResolution: [],
                                           artifactTransforms: [], projectTotals: [], tasks: tasks, declaredOutcome: outcome)
                try save(BuildDetail(record: row, report: report), stamp: "simulated")
            }
        }
    }
}
