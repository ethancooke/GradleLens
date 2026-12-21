import Foundation

public struct LifecycleBoundaries: Hashable, Codable, Sendable {
    public let settingsDuration: TimeInterval?
    public let projectEvaluationDuration: TimeInterval?
    public let settingsStartOffset: TimeInterval?
    public let projectEvaluationStartOffset: TimeInterval?
    public let coverage: EvidenceState

    public init(
        settingsDuration: TimeInterval? = nil,
        projectEvaluationDuration: TimeInterval? = nil,
        settingsStartOffset: TimeInterval? = nil,
        projectEvaluationStartOffset: TimeInterval? = nil,
        coverage: EvidenceState? = nil
    ) {
        self.settingsDuration = settingsDuration
        self.projectEvaluationDuration = projectEvaluationDuration
        self.settingsStartOffset = settingsStartOffset
        self.projectEvaluationStartOffset = projectEvaluationStartOffset
        if let coverage {
            self.coverage = coverage
        } else if settingsDuration != nil && projectEvaluationDuration != nil {
            self.coverage = .observed
        } else if settingsDuration != nil || projectEvaluationDuration != nil {
            self.coverage = .partial
        } else {
            self.coverage = .missing
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        settingsDuration = try container.decodeIfPresent(TimeInterval.self, forKey: .settingsDuration)
        projectEvaluationDuration = try container.decodeIfPresent(TimeInterval.self, forKey: .projectEvaluationDuration)
        settingsStartOffset = try container.decodeIfPresent(TimeInterval.self, forKey: .settingsStartOffset)
        projectEvaluationStartOffset = try container.decodeIfPresent(TimeInterval.self, forKey: .projectEvaluationStartOffset)
        coverage = try container.decodeIfPresent(EvidenceState.self, forKey: .coverage) ?? .missing
    }
}

public struct ElapsedInterval: Identifiable, Hashable, Codable, Sendable {
    public enum Kind: String, Codable, Hashable, Sendable, CaseIterable {
        case beforeFirstTask
        case settingsEvaluation
        case projectEvaluation
        case unexplainedBeforeTasks
        case activeTaskWork
        case taskGaps
        case afterLastTask
        case unexplainedOutsideTasks
    }

    public let id: String
    public let kind: Kind
    public let label: String
    public let duration: TimeInterval
    public let startOffset: TimeInterval?
    public let isExplained: Bool
    public let note: String

    public init(
        id: String,
        kind: Kind,
        label: String,
        duration: TimeInterval,
        startOffset: TimeInterval? = nil,
        isExplained: Bool,
        note: String
    ) {
        self.id = id
        self.kind = kind
        self.label = label
        self.duration = duration
        self.startOffset = startOffset
        self.isExplained = isExplained
        self.note = note
    }
}

public struct ElapsedAccounting: Hashable, Codable, Sendable {
    public static let significantThreshold: TimeInterval = 0.001
    public static let reconciliationTolerance: TimeInterval = 1e-6

    public let basis: TimingBasis
    public let clientElapsed: TimeInterval?
    public let taskSpan: TimeInterval?
    public let cumulativeTaskWork: TimeInterval
    public let activeTaskTime: TimeInterval?
    public let parallelOverlapSaved: TimeInterval?
    public let taskGaps: TimeInterval?
    public let beforeFirstTask: TimeInterval?
    public let afterLastTask: TimeInterval?
    public let boundaries: LifecycleBoundaries?
    public let intervals: [ElapsedInterval]
    public let missingClientBoundsNote: String?
    public let missingBoundariesNote: String?

    public var unexplainedTotal: TimeInterval {
        intervals.reduce(0) { $0 + ($1.isExplained ? 0 : $1.duration) }
    }

    public var wallClockTotal: TimeInterval {
        intervals.reduce(0) { $0 + $1.duration }
    }

    public static func analyze(
        detail: BuildDetail,
        boundaries: LifecycleBoundaries? = nil
    ) -> ElapsedAccounting? {
        ElapsedAccounting(detail: detail, boundaries: boundaries)
    }

    public init?(detail: BuildDetail, boundaries: LifecycleBoundaries? = nil) {
        let basis = detail.record.context.basis
        guard basis == .client || basis == .span else { return nil }
        guard detail.record.duration.isFinite, detail.record.duration >= 0 else { return nil }

        let tasks = detail.report?.tasks ?? []
        let hasUniquePaths = Set(tasks.map(\.path)).count == tasks.count
        let allValidOffsets = !tasks.isEmpty && hasUniquePaths && tasks.allSatisfy {
            guard let offset = $0.startOffset else { return false }
            return offset.isFinite && offset >= 0 && $0.duration.isFinite && $0.duration >= 0
        }

        switch basis {
        case .client:
            let clientTotal = detail.record.duration
            let missingBounds: String? = nil

            if allValidOffsets {
                let timing = TaskTiming(tasks)
                guard timing.first + timing.span <= clientTotal + Self.reconciliationTolerance else { return nil }
                let before = timing.first
                let span = timing.span
                let active = timing.busy
                let gaps = max(0, span - active)
                let after = max(0, clientTotal - before - span)
                let overlap = max(0, timing.work - active)

                let (preIntervals, preNote) = Self.decomposePreTask(
                    window: before,
                    boundaries: boundaries,
                    hasTasks: true
                )
                var rows = preIntervals
                if active > 1e-9 {
                    rows.append(ElapsedInterval(
                        id: "active-task-work",
                        kind: .activeTaskWork,
                        label: "Active task execution",
                        duration: active,
                        startOffset: before,
                        isExplained: true,
                        note: overlap > Self.significantThreshold
                            ? "Wall-clock union of running tasks (parallel overlap counted once; cumulative task work is separate)."
                            : "Wall-clock time with at least one task running."
                    ))
                }
                if gaps > 1e-9 {
                    rows.append(ElapsedInterval(
                        id: "task-gaps",
                        kind: .taskGaps,
                        label: "Gaps between tasks",
                        duration: gaps,
                        startOffset: nil,
                        isExplained: false,
                        note: "Time inside the task span with no observed task running (scheduling, worker waits, or uninstrumented work)."
                    ))
                }
                if after > Self.significantThreshold {
                    rows.append(ElapsedInterval(
                        id: "after-last-task",
                        kind: .afterLastTask,
                        label: "After last task (unexplained post-task / client shutdown)",
                        duration: after,
                        startOffset: before + span,
                        isExplained: false,
                        note: "Wall-clock time between the last task finish and client process exit."
                    ))
                } else if after > 1e-9 {
                    rows.append(ElapsedInterval(
                        id: "after-last-task",
                        kind: .afterLastTask,
                        label: "After last task (sub-millisecond residual)",
                        duration: after,
                        startOffset: before + span,
                        isExplained: false,
                        note: "Sub-millisecond remainder between last task finish and client exit."
                    ))
                }

                self.basis = basis
                self.clientElapsed = clientTotal
                self.taskSpan = span
                self.cumulativeTaskWork = timing.work
                self.activeTaskTime = active
                self.parallelOverlapSaved = overlap
                self.taskGaps = gaps
                self.beforeFirstTask = before
                self.afterLastTask = after
                self.boundaries = boundaries
                self.intervals = rows
                self.missingClientBoundsNote = missingBounds
                self.missingBoundariesNote = preNote
            } else if tasks.isEmpty {
                let (preIntervals, preNote) = Self.decomposePreTask(
                    window: clientTotal,
                    boundaries: boundaries,
                    hasTasks: false
                )
                self.basis = basis
                self.clientElapsed = clientTotal
                self.taskSpan = nil
                self.cumulativeTaskWork = 0
                self.activeTaskTime = nil
                self.parallelOverlapSaved = nil
                self.taskGaps = nil
                self.beforeFirstTask = nil
                self.afterLastTask = nil
                self.boundaries = boundaries
                self.intervals = preIntervals
                self.missingClientBoundsNote = missingBounds
                self.missingBoundariesNote = preNote
            } else {
                return nil
            }

        case .span:
            guard allValidOffsets else { return nil }
            let timing = TaskTiming(tasks)
            guard abs(timing.span - detail.record.duration) <= Self.reconciliationTolerance else { return nil }
            let span = timing.span
            let active = timing.busy
            let gaps = max(0, span - active)
            let overlap = max(0, timing.work - active)

            var rows: [ElapsedInterval] = []
            if active > 1e-9 {
                rows.append(ElapsedInterval(
                    id: "active-task-work",
                    kind: .activeTaskWork,
                    label: "Active task execution",
                    duration: active,
                    startOffset: 0,
                    isExplained: true,
                    note: overlap > Self.significantThreshold
                        ? "Wall-clock union of running tasks inside the task span (parallel overlap counted once)."
                        : "Wall-clock time with at least one task running inside the task span."
                ))
            }
            if gaps > 1e-9 {
                rows.append(ElapsedInterval(
                    id: "task-gaps",
                    kind: .taskGaps,
                    label: "Gaps between tasks",
                    duration: gaps,
                    startOffset: nil,
                    isExplained: false,
                    note: "Time inside the task span with no observed task running."
                ))
            }

            self.basis = basis
            self.clientElapsed = nil
            self.taskSpan = span
            self.cumulativeTaskWork = timing.work
            self.activeTaskTime = active
            self.parallelOverlapSaved = overlap
            self.taskGaps = gaps
            self.beforeFirstTask = nil
            self.afterLastTask = nil
            self.boundaries = boundaries
            self.intervals = rows
            self.missingClientBoundsNote = "Client bounds were not captured for this automatic run. Startup, configuration, and post-task shutdown fall outside the observed task span."
            self.missingBoundariesNote = boundaries == nil
                ? "Lifecycle boundaries are not aligned without client bounds."
                : nil

        case .unavailable, .legacy, .profile:
            return nil
        }
    }

    private static func validDuration(_ value: TimeInterval?) -> TimeInterval? {
        guard let value, value.isFinite, value >= 0 else { return nil }
        return value
    }

    private static func validOffset(_ value: TimeInterval?) -> TimeInterval? {
        guard let value, value.isFinite, value >= 0 else { return nil }
        return value
    }

    private static func decomposePreTask(
        window: TimeInterval,
        boundaries: LifecycleBoundaries?,
        hasTasks: Bool
    ) -> ([ElapsedInterval], String?) {
        let rawSettings = validDuration(boundaries?.settingsDuration)
        let rawProjects = validDuration(boundaries?.projectEvaluationDuration)
        let rawSettingsOffset = validOffset(boundaries?.settingsStartOffset)
        let rawProjectsOffset = validOffset(boundaries?.projectEvaluationStartOffset)

        let missingNote: String?
        if boundaries == nil || (rawSettings == nil && rawProjects == nil) || boundaries?.coverage == .missing {
            missingNote = "Lifecycle boundaries were not observed (for example, configuration-cache reuse or an older collector). Unmeasured pre-task time is labeled unexplained rather than assumed zero."
        } else if boundaries?.coverage == .partial || (rawSettings == nil) != (rawProjects == nil) {
            missingNote = "Lifecycle boundaries are partial. Only callbacks observed in this invocation are separated; remaining pre-task time is labeled unexplained."
        } else {
            missingNote = nil
        }

        let (settingsAllocated, projectsAllocated, settingsStart, projectsStart, overlapClamped) =
            allocateLifecycle(
                window: window,
                rawSettings: rawSettings,
                rawProjects: rawProjects,
                rawSettingsOffset: rawSettingsOffset,
                rawProjectsOffset: rawProjectsOffset
            )

        var rows: [ElapsedInterval] = []
        if settingsAllocated > 1e-9 {
            rows.append(ElapsedInterval(
                id: "settings-evaluation",
                kind: .settingsEvaluation,
                label: "Settings evaluation",
                duration: settingsAllocated,
                startOffset: settingsStart,
                isExplained: true,
                note: "Measured from beforeSettings to settingsEvaluated."
            ))
        }
        if projectsAllocated > 1e-9 {
            rows.append(ElapsedInterval(
                id: "project-evaluation",
                kind: .projectEvaluation,
                label: "Project evaluation",
                duration: projectsAllocated,
                startOffset: projectsStart,
                isExplained: true,
                note: overlapClamped
                    ? "Measured from projectsLoaded to projectsEvaluated (overlap with settings or window bound excluded to avoid double counting)."
                    : "Measured from projectsLoaded to projectsEvaluated."
            ))
        }

        let residual = max(0, window - settingsAllocated - projectsAllocated)
        if residual > 1e-9 {
            if hasTasks {
                let isSignificant = residual > significantThreshold
                let label = isSignificant
                    ? "Unexplained before first task (startup, daemon, task graph or unmeasured configuration)"
                    : "Unexplained before first task (sub-millisecond residual)"
                let note: String
                if boundaries == nil || (rawSettings == nil && rawProjects == nil) {
                    note = "Lifecycle boundaries were not captured; all pre-task time remains unexplained rather than assumed zero."
                } else if isSignificant {
                    note = "Time before the first task not covered by measured settings or project evaluation callbacks."
                } else {
                    note = "Sub-millisecond remainder before the first task from clock rounding."
                }
                rows.append(ElapsedInterval(
                    id: "unexplained-before-tasks",
                    kind: .unexplainedBeforeTasks,
                    label: label,
                    duration: residual,
                    startOffset: nil,
                    isExplained: false,
                    note: note
                ))
            } else {
                let isSignificant = residual > significantThreshold
                rows.append(ElapsedInterval(
                    id: "unexplained-outside-tasks",
                    kind: .unexplainedOutsideTasks,
                    label: isSignificant
                        ? "Unexplained outside tasks (no tasks executed)"
                        : "Unexplained outside tasks (sub-millisecond residual)",
                    duration: residual,
                    startOffset: nil,
                    isExplained: false,
                    note: "Client time not accounted for by measured lifecycle callbacks or executed tasks."
                ))
            }
        }

        return (rows, missingNote)
    }

    private static func allocateLifecycle(
        window: TimeInterval,
        rawSettings: TimeInterval?,
        rawProjects: TimeInterval?,
        rawSettingsOffset: TimeInterval?,
        rawProjectsOffset: TimeInterval?
    ) -> (settings: TimeInterval, projects: TimeInterval, settingsStart: TimeInterval?, projectsStart: TimeInterval?, clamped: Bool) {
        var clamped = false
        var settingsAllocated = 0.0
        var projectsAllocated = 0.0
        var settingsStart: TimeInterval?
        var projectsStart: TimeInterval?

        if let sDur = rawSettings {
            let sStart = rawSettingsOffset ?? 0
            if sStart >= window {
                clamped = true
                settingsAllocated = 0
            } else {
                let available = max(0, window - sStart)
                if sDur > available { clamped = true }
                settingsAllocated = min(sDur, available)
                settingsStart = rawSettingsOffset != nil ? sStart : nil
            }
        }

        if let pDur = rawProjects {
            if let sDur = rawSettings, let sOff = rawSettingsOffset, let pOff = rawProjectsOffset {
                let sEnd = min(window, sOff + sDur)
                let pStart = min(window, pOff)
                let pEnd = min(window, pOff + pDur)
                if pEnd < pOff + pDur { clamped = true }
                let rawLength = max(0, pEnd - pStart)
                let overlap = max(0, min(sEnd, pEnd) - max(sOff, pStart))
                if overlap > 0 { clamped = true }
                let nonOverlapping = max(0, rawLength - overlap)
                let remaining = max(0, window - settingsAllocated)
                if nonOverlapping > remaining { clamped = true }
                projectsAllocated = min(nonOverlapping, remaining)
                projectsStart = pOff
            } else {
                let remaining = max(0, window - settingsAllocated)
                if pDur > remaining { clamped = true }
                projectsAllocated = min(pDur, remaining)
                projectsStart = rawProjectsOffset
            }
        }

        return (settingsAllocated, projectsAllocated, settingsStart, projectsStart, clamped)
    }
}
