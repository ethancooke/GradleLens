import Foundation

public struct TaskOrderingEdge: Hashable, Codable, Sendable {
    public enum EdgeKind: String, Hashable, Codable, Sendable, CaseIterable {
        case dependsOn
        case mustRunAfter
        case shouldRunAfter
        case finalizedBy

        public var displayName: String { rawValue }
    }

    public enum Provenance: String, Hashable, Codable, Sendable, CaseIterable {
        case verifiedTaskGraph
        case scriptRuleReference

        public var displayName: String {
            switch self {
            case .verifiedTaskGraph: "Verified edge"
            case .scriptRuleReference: "Script rule clue"
            }
        }
    }

    public let fromTask: String
    public let toTask: String
    public let kind: EdgeKind
    public let provenance: Provenance
    public let sourceLocation: String?

    public init(
        fromTask: String,
        toTask: String,
        kind: EdgeKind,
        provenance: Provenance,
        sourceLocation: String? = nil
    ) {
        self.fromTask = fromTask
        self.toTask = toTask
        self.kind = kind
        self.provenance = provenance
        self.sourceLocation = sourceLocation
    }

    public var isUnanchoredScriptReference: Bool {
        provenance == .scriptRuleReference && (fromTask.isEmpty || toTask.isEmpty)
    }

    public func matches(predecessor: String, successor: String) -> Bool {
        switch provenance {
        case .verifiedTaskGraph:
            return fromTask == predecessor && toTask == successor
        case .scriptRuleReference:
            if !fromTask.isEmpty && !toTask.isEmpty {
                return fromTask == predecessor && toTask == successor
            }
            if !fromTask.isEmpty {
                return fromTask == predecessor
            }
            if !toTask.isEmpty {
                return toTask == successor
            }
            return false
        }
    }
}

public struct TaskDependencyGraph: Hashable, Codable, Sendable {
    public static let incompleteDefaultNote =
        "A complete task dependency graph was not recorded. Task overlap alone cannot establish a critical path."

    public let edges: [TaskOrderingEdge]
    public let isComplete: Bool
    public let completenessNote: String

    public init(
        edges: [TaskOrderingEdge] = [],
        isComplete: Bool = false,
        completenessNote: String? = nil
    ) {
        self.edges = edges
        self.isComplete = isComplete
        self.completenessNote = completenessNote ?? (
            isComplete
                ? "Complete verified task dependency graph recorded."
                : Self.incompleteDefaultNote
        )
    }
}

public struct ConcurrencySlice: Identifiable, Hashable, Sendable {
    public var id: String { "\(startOffset)-\(endOffset)" }
    public let startOffset: TimeInterval
    public let endOffset: TimeInterval
    public let activeTasks: [String]

    public var concurrency: Int { activeTasks.count }
    public var duration: TimeInterval { max(0, endOffset - startOffset) }

    public init(startOffset: TimeInterval, endOffset: TimeInterval, activeTasks: [String]) {
        self.startOffset = startOffset
        self.endOffset = endOffset
        self.activeTasks = activeTasks
    }
}

public enum CriticalPathResult: Hashable, Sendable {
    case verified(tasks: [String], totalDuration: TimeInterval, edges: [TaskOrderingEdge])
    case unavailable(reason: String)

    public var isVerified: Bool {
        if case .verified = self { return true }
        return false
    }
}

public struct ConcurrencyProfile: Hashable, Sendable {
    public let slices: [ConcurrencySlice]
    public let work: TimeInterval
    public let busy: TimeInterval
    public let span: TimeInterval
    public let firstOffset: TimeInterval
    public let overlapWork: TimeInterval
    public let gapTime: TimeInterval
    public let peakConcurrency: Int
    public let averageConcurrency: Double
    public let effectiveParallelism: Double
    public let taskCount: Int
    public let observedTaskCount: Int
    public let graph: TaskDependencyGraph?
    public let criticalPath: CriticalPathResult

    public init(tasks: [ProfileTask], graph: TaskDependencyGraph? = nil) {
        taskCount = tasks.count
        let timed = tasks
            .filter { task in
                guard let start = task.startOffset else { return false }
                return start.isFinite && start >= 0 && task.duration.isFinite && task.duration >= 0
            }
            .sorted { lhs, rhs in
                let ls = lhs.startOffset ?? 0
                let rs = rhs.startOffset ?? 0
                return ls == rs ? lhs.path < rhs.path : ls < rs
            }
        observedTaskCount = timed.count

        let positive = timed.filter { $0.duration > 0 }
        let builtSlices = Self.sweepLine(positive)
        slices = builtSlices

        let totalWork = timed.reduce(0.0) { $0 + $1.duration }
        let totalBusy = builtSlices.reduce(0.0) { $0 + $1.duration }
        let start = timed.first?.startOffset ?? 0
        let end = timed.map { ($0.startOffset ?? 0) + $0.duration }.max() ?? start
        let totalSpan = timed.isEmpty ? 0 : max(0, end - start)

        work = totalWork
        busy = totalBusy
        span = totalSpan
        firstOffset = start
        overlapWork = max(0, totalWork - totalBusy)
        gapTime = max(0, totalSpan - totalBusy)
        peakConcurrency = builtSlices.map(\.concurrency).max() ?? 0
        averageConcurrency = totalBusy > 0 ? totalWork / totalBusy : 0
        effectiveParallelism = totalSpan > 0 ? totalWork / totalSpan : 0
        self.graph = graph
        criticalPath = ParallelismAnalysis.criticalPath(tasks: tasks, graph: graph)
    }

    private struct Event {
        let time: TimeInterval
        let isStart: Bool
        let path: String
    }

    private static func sweepLine(_ tasks: [ProfileTask]) -> [ConcurrencySlice] {
        guard !tasks.isEmpty else { return [] }
        var events: [Event] = []
        events.reserveCapacity(tasks.count * 2)
        for task in tasks {
            guard let start = task.startOffset else { continue }
            events.append(Event(time: start, isStart: true, path: task.path))
            events.append(Event(time: start + task.duration, isStart: false, path: task.path))
        }
        // End events before start events at the same timestamp so adjacent tasks do not inflate concurrency.
        events.sort { lhs, rhs in
            if lhs.time != rhs.time { return lhs.time < rhs.time }
            if lhs.isStart != rhs.isStart { return !lhs.isStart }
            return lhs.path < rhs.path
        }

        var activeCounts: [String: Int] = [:]
        var result: [ConcurrencySlice] = []
        var index = 0
        while index < events.count {
            let currentTime = events[index].time
            while index < events.count && events[index].time == currentTime {
                let event = events[index]
                if event.isStart {
                    activeCounts[event.path, default: 0] += 1
                } else if let count = activeCounts[event.path] {
                    if count <= 1 {
                        activeCounts.removeValue(forKey: event.path)
                    } else {
                        activeCounts[event.path] = count - 1
                    }
                }
                index += 1
            }
            if index < events.count {
                let nextTime = events[index].time
                if nextTime - currentTime > 1e-9 && !activeCounts.isEmpty {
                    let active = activeCounts.keys.sorted()
                    result.append(ConcurrencySlice(startOffset: currentTime, endOffset: nextTime, activeTasks: active))
                }
            }
        }
        return result
    }
}

public struct SerializedTaskPair: Identifiable, Hashable, Sendable {
    public var id: String { "\(firstTask)->\(secondTask)" }
    public let firstTask: String
    public let secondTask: String
    public let overlapInBaseline: TimeInterval
    public let overlapInCandidate: TimeInterval
    public let gapInCandidate: TimeInterval
    public let orderingEdge: TaskOrderingEdge?

    public init(
        firstTask: String,
        secondTask: String,
        overlapInBaseline: TimeInterval,
        overlapInCandidate: TimeInterval,
        gapInCandidate: TimeInterval,
        orderingEdge: TaskOrderingEdge?
    ) {
        self.firstTask = firstTask
        self.secondTask = secondTask
        self.overlapInBaseline = overlapInBaseline
        self.overlapInCandidate = overlapInCandidate
        self.gapInCandidate = gapInCandidate
        self.orderingEdge = orderingEdge
    }
}

public struct TaskDurationDelta: Identifiable, Hashable, Sendable {
    public var id: String { taskPath }
    public let taskPath: String
    public let baselineDuration: TimeInterval
    public let candidateDuration: TimeInterval
    public var delta: TimeInterval { candidateDuration - baselineDuration }

    public init(taskPath: String, baselineDuration: TimeInterval, candidateDuration: TimeInterval) {
        self.taskPath = taskPath
        self.baselineDuration = baselineDuration
        self.candidateDuration = candidateDuration
    }
}

public enum ParallelismDriver: String, Hashable, Sendable {
    case slowerWorkOnly
    case lostOverlapOnly
    case bothSlowerWorkAndLostOverlap
    case noRegression

    public var displayName: String {
        switch self {
        case .slowerWorkOnly: "Slower individual work"
        case .lostOverlapOnly: "Lost overlap"
        case .bothSlowerWorkAndLostOverlap: "Slower work and lost overlap"
        case .noRegression: "No parallelism or work regression"
        }
    }

    public var explanation: String {
        switch self {
        case .slowerWorkOnly:
            "Cumulative task duration increased without a net loss in overlapping work."
        case .lostOverlapOnly:
            "Task durations did not increase overall; work that previously overlapped ran sequentially."
        case .bothSlowerWorkAndLostOverlap:
            "Individual tasks took longer and less work overlapped between them. Both effects contributed to the longer task span."
        case .noRegression:
            "Neither cumulative task work nor lost overlap increased by at least 1ms."
        }
    }
}

public struct ParallelismComparison: Hashable, Sendable {
    public static let baselineOverlapThreshold: TimeInterval = 0.01
    public static let candidateOverlapThreshold: TimeInterval = 0.001
    public static let regressionThreshold: TimeInterval = 0.001

    public let baseline: ConcurrencyProfile
    public let candidate: ConcurrencyProfile
    public let graph: TaskDependencyGraph?
    public let slowerIndividualWorkDelta: TimeInterval
    public let lostOverlapDelta: TimeInterval
    public let gapDelta: TimeInterval
    public let spanDelta: TimeInterval
    public let serializedPairs: [SerializedTaskPair]
    public let slowerTasks: [TaskDurationDelta]
    public let driver: ParallelismDriver

    public var criticalPath: CriticalPathResult { candidate.criticalPath }

    public init(baseline: [ProfileTask], candidate: [ProfileTask], graph: TaskDependencyGraph? = nil) {
        let baseProfile = ConcurrencyProfile(tasks: baseline, graph: graph)
        let candidateProfile = ConcurrencyProfile(tasks: candidate, graph: graph)
        self.baseline = baseProfile
        self.candidate = candidateProfile
        self.graph = graph

        // Task span delta = slower work delta + lost overlap delta + gap delta.
        let workDelta = candidateProfile.work - baseProfile.work
        let overlapDelta = (baseProfile.work - baseProfile.busy) - (candidateProfile.work - candidateProfile.busy)
        let gapsDelta = (candidateProfile.span - candidateProfile.busy) - (baseProfile.span - baseProfile.busy)

        slowerIndividualWorkDelta = workDelta
        lostOverlapDelta = overlapDelta
        gapDelta = gapsDelta
        spanDelta = candidateProfile.span - baseProfile.span

        let hasSlowerWork = workDelta >= Self.regressionThreshold
        let hasLostOverlap = overlapDelta >= Self.regressionThreshold
        switch (hasSlowerWork, hasLostOverlap) {
        case (true, true): driver = .bothSlowerWorkAndLostOverlap
        case (true, false): driver = .slowerWorkOnly
        case (false, true): driver = .lostOverlapOnly
        case (false, false): driver = .noRegression
        }

        serializedPairs = Self.findSerializedPairs(
            baseline: baseline,
            candidate: candidate,
            edges: graph?.edges ?? []
        )
        slowerTasks = Self.findSlowerTasks(baseline: baseline, candidate: candidate)
    }

    public init(baseline: BuildDetail, candidate: BuildDetail, graph: TaskDependencyGraph? = nil) {
        let baseTasks = baseline.report?.tasks ?? []
        let candidateTasks = candidate.report?.tasks ?? []
        let effectiveGraph: TaskDependencyGraph?
        if let graph {
            effectiveGraph = graph
        } else if let trace = candidate.report?.trace {
            effectiveGraph = ParallelismAnalysis.incompleteGraph(from: trace, tasks: candidateTasks)
        } else {
            effectiveGraph = nil
        }
        self.init(baseline: baseTasks, candidate: candidateTasks, graph: effectiveGraph)
    }

    private static func findSlowerTasks(baseline: [ProfileTask], candidate: [ProfileTask]) -> [TaskDurationDelta] {
        let baseByPath = Dictionary(baseline.map { ($0.path, $0.duration) }, uniquingKeysWith: +)
        let candByPath = Dictionary(candidate.map { ($0.path, $0.duration) }, uniquingKeysWith: +)
        var deltas: [TaskDurationDelta] = []
        for (path, candDuration) in candByPath {
            let baseDuration = baseByPath[path] ?? 0
            if candDuration - baseDuration >= Self.regressionThreshold {
                deltas.append(TaskDurationDelta(taskPath: path, baselineDuration: baseDuration, candidateDuration: candDuration))
            }
        }
        return deltas.sorted { lhs, rhs in
            if abs(lhs.delta - rhs.delta) > 1e-9 { return lhs.delta > rhs.delta }
            return lhs.taskPath < rhs.taskPath
        }
    }

    private static func findSerializedPairs(
        baseline: [ProfileTask],
        candidate: [ProfileTask],
        edges: [TaskOrderingEdge]
    ) -> [SerializedTaskPair] {
        let baseTimed = uniqueTimedTasks(baseline)
        let candTimed = uniqueTimedTasks(candidate)
        let sharedPaths = Set(baseTimed.keys).intersection(candTimed.keys).sorted()
        guard sharedPaths.count >= 2 else { return [] }

        var pairs: [SerializedTaskPair] = []
        for i in 0..<sharedPaths.count {
            for j in (i + 1)..<sharedPaths.count {
                let pathA = sharedPaths[i]
                let pathB = sharedPaths[j]
                guard let baseA = baseTimed[pathA], let baseB = baseTimed[pathB],
                      let candA = candTimed[pathA], let candB = candTimed[pathB] else { continue }

                let baseOverlap = overlap(baseA, baseB)
                guard baseOverlap > Self.baselineOverlapThreshold else { continue }

                let candOverlap = overlap(candA, candB)
                guard candOverlap <= Self.candidateOverlapThreshold else { continue }

                let first: (path: String, start: TimeInterval, end: TimeInterval)
                let second: (path: String, start: TimeInterval, end: TimeInterval)
                if candA.start < candB.start || (candA.start == candB.start && pathA < pathB) {
                    first = (pathA, candA.start, candA.end)
                    second = (pathB, candB.start, candB.end)
                } else {
                    first = (pathB, candB.start, candB.end)
                    second = (pathA, candA.start, candA.end)
                }

                let gap = max(0, second.start - first.end)
                let matchedEdge = bestMatchingEdge(predecessor: first.path, successor: second.path, edges: edges)
                pairs.append(SerializedTaskPair(
                    firstTask: first.path,
                    secondTask: second.path,
                    overlapInBaseline: baseOverlap,
                    overlapInCandidate: candOverlap,
                    gapInCandidate: gap,
                    orderingEdge: matchedEdge
                ))
            }
        }
        return pairs.sorted { lhs, rhs in
            if abs(lhs.overlapInBaseline - rhs.overlapInBaseline) > 1e-9 {
                return lhs.overlapInBaseline > rhs.overlapInBaseline
            }
            if lhs.firstTask != rhs.firstTask { return lhs.firstTask < rhs.firstTask }
            return lhs.secondTask < rhs.secondTask
        }
    }

    private struct Interval {
        let start: TimeInterval
        let end: TimeInterval
    }

    private static func uniqueTimedTasks(_ tasks: [ProfileTask]) -> [String: Interval] {
        var counts: [String: Int] = [:]
        var map: [String: Interval] = [:]
        for task in tasks {
            counts[task.path, default: 0] += 1
            guard let start = task.startOffset, start.isFinite, start >= 0,
                  task.duration.isFinite, task.duration > 0 else { continue }
            map[task.path] = Interval(start: start, end: start + task.duration)
        }
        return map.filter { counts[$0.key] == 1 }
    }

    private static func overlap(_ a: Interval, _ b: Interval) -> TimeInterval {
        max(0, min(a.end, b.end) - max(a.start, b.start))
    }

    private static func bestMatchingEdge(
        predecessor: String,
        successor: String,
        edges: [TaskOrderingEdge]
    ) -> TaskOrderingEdge? {
        if let verified = edges.first(where: {
            $0.provenance == .verifiedTaskGraph && $0.matches(predecessor: predecessor, successor: successor)
        }) {
            return verified
        }
        return edges.first(where: {
            $0.provenance == .scriptRuleReference && $0.matches(predecessor: predecessor, successor: successor)
        })
    }
}

public enum ParallelismAnalysis: Sendable {
    public static func incompleteGraph(from trace: BuildTrace?, tasks: [ProfileTask]) -> TaskDependencyGraph {
        let hints = extractScriptOrderingHints(from: trace, tasks: tasks)
        let note = hints.isEmpty
            ? TaskDependencyGraph.incompleteDefaultNote
            : "Only script rule text references were recorded. A complete task dependency graph was not captured, so a critical path cannot be claimed."
        return TaskDependencyGraph(edges: hints, isComplete: false, completenessNote: note)
    }

    public static func extractScriptOrderingHints(from trace: BuildTrace?, tasks: [ProfileTask]) -> [TaskOrderingEdge] {
        guard let trace else { return [] }
        let knownTaskPaths = Set(tasks.map(\.path))
        var edges: [TaskOrderingEdge] = []
        for script in trace.scripts {
            let projectPrefix = subprojectPrefix(for: script.file)
            for marker in script.markers {
                guard let kind = TaskOrderingEdge.EdgeKind(rawValue: marker.kind) else { continue }
                let resolved = resolveTaskName(
                    marker.name,
                    projectPrefix: projectPrefix,
                    knownTaskPaths: knownTaskPaths
                )
                let location = "\(script.file):\(marker.line)"
                switch kind {
                case .dependsOn, .mustRunAfter, .shouldRunAfter:
                    edges.append(TaskOrderingEdge(
                        fromTask: resolved,
                        toTask: "",
                        kind: kind,
                        provenance: .scriptRuleReference,
                        sourceLocation: location
                    ))
                case .finalizedBy:
                    edges.append(TaskOrderingEdge(
                        fromTask: "",
                        toTask: resolved,
                        kind: kind,
                        provenance: .scriptRuleReference,
                        sourceLocation: location
                    ))
                }
            }
        }
        return edges
    }

    public static func criticalPath(tasks: [ProfileTask], graph: TaskDependencyGraph?) -> CriticalPathResult {
        guard let graph, graph.isComplete else {
            return .unavailable(reason: TaskDependencyGraph.incompleteDefaultNote)
        }
        guard graph.edges.allSatisfy({ $0.provenance == .verifiedTaskGraph }) else {
            return .unavailable(reason: "Dependency graph contains unverified script rule references. A complete verified task graph is required before claiming a critical path.")
        }
        guard graph.edges.allSatisfy({ !$0.fromTask.isEmpty && !$0.toTask.isEmpty }) else {
            return .unavailable(reason: "Dependency graph contains incomplete ordering edges without both predecessor and successor tasks.")
        }
        guard !tasks.isEmpty else {
            return .unavailable(reason: "No task timings were recorded, so a critical path cannot be computed.")
        }

        var durations: [String: TimeInterval] = [:]
        durations.reserveCapacity(tasks.count)
        for task in tasks {
            guard task.duration.isFinite && task.duration >= 0 else {
                return .unavailable(reason: "Task timings contain invalid durations, so a critical path cannot be computed.")
            }
            if durations[task.path] != nil {
                return .unavailable(reason: "Duplicate task paths prevent computing an unambiguous critical path.")
            }
            durations[task.path] = task.duration
        }

        let nodes = durations.keys.sorted()
        var adjacency: [String: [TaskOrderingEdge]] = [:]
        var inDegree: [String: Int] = Dictionary(uniqueKeysWithValues: nodes.map { ($0, 0) })
        var seenPairs: Set<String> = []

        for edge in graph.edges {
            guard durations[edge.fromTask] != nil, durations[edge.toTask] != nil else {
                return .unavailable(reason: "Dependency graph references tasks without recorded timings.")
            }
            let pairKey = "\(edge.fromTask)->\(edge.toTask)"
            guard seenPairs.insert(pairKey).inserted else { continue }
            adjacency[edge.fromTask, default: []].append(edge)
            inDegree[edge.toTask, default: 0] += 1
        }

        var queue = nodes.filter { inDegree[$0] == 0 }
        var topoOrder: [String] = []
        topoOrder.reserveCapacity(nodes.count)

        while !queue.isEmpty {
            let current = queue.removeFirst()
            topoOrder.append(current)
            let outgoing = (adjacency[current] ?? []).sorted { $0.toTask < $1.toTask }
            for edge in outgoing {
                let nextInDegree = (inDegree[edge.toTask] ?? 0) - 1
                inDegree[edge.toTask] = nextInDegree
                if nextInDegree == 0 {
                    queue.append(edge.toTask)
                }
            }
        }

        guard topoOrder.count == nodes.count else {
            return .unavailable(reason: "Dependency graph contains a cycle and cannot establish a critical path.")
        }

        var dist = durations
        var prevNode: [String: String] = [:]
        var prevEdge: [String: TaskOrderingEdge] = [:]

        for node in topoOrder {
            let currentDist = dist[node] ?? 0
            let outgoing = (adjacency[node] ?? []).sorted { $0.toTask < $1.toTask }
            for edge in outgoing {
                let target = edge.toTask
                let candidate = currentDist + (durations[target] ?? 0)
                let existing = dist[target] ?? 0
                if candidate > existing + 1e-12 || (abs(candidate - existing) <= 1e-12 && prevNode[target] == nil) {
                    dist[target] = candidate
                    prevNode[target] = node
                    prevEdge[target] = edge
                }
            }
        }

        guard let endNode = nodes.max(by: { lhs, rhs in
            let ld = dist[lhs] ?? 0
            let rd = dist[rhs] ?? 0
            if abs(ld - rd) > 1e-12 { return ld < rd }
            return lhs > rhs
        }) else {
            return .unavailable(reason: "No task timings were recorded, so a critical path cannot be computed.")
        }

        var pathTasks: [String] = [endNode]
        var pathEdges: [TaskOrderingEdge] = []
        var cursor = endNode
        while let predecessor = prevNode[cursor], let edge = prevEdge[cursor] {
            pathTasks.append(predecessor)
            pathEdges.append(edge)
            cursor = predecessor
        }
        pathTasks.reverse()
        pathEdges.reverse()

        return .verified(tasks: pathTasks, totalDuration: dist[endNode] ?? 0, edges: pathEdges)
    }

    private static func subprojectPrefix(for scriptFile: String) -> String? {
        let components = scriptFile.split(separator: "/").map(String.init)
        guard components.count >= 2 else { return nil }
        return ":" + components.dropLast().joined(separator: ":") + ":"
    }

    private static func resolveTaskName(
        _ name: String,
        projectPrefix: String?,
        knownTaskPaths: Set<String>
    ) -> String {
        if name.hasPrefix(":") {
            return name
        }
        if let projectPrefix {
            let scoped = projectPrefix + name
            if knownTaskPaths.contains(scoped) {
                return scoped
            }
        } else {
            let rootScoped = ":" + name
            if knownTaskPaths.contains(rootScoped) {
                return rootScoped
            }
        }
        return name
    }
}
