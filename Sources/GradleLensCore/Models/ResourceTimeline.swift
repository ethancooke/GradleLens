import Foundation

public enum ResourceProcessScope: String, Codable, Hashable, Sendable {
    case gradleDaemon = "Gradle daemon process"
    case trackedProcess = "Tracked process"
    case machineWide = "Machine-wide"

    public var isProcessScoped: Bool {
        self != .machineWide
    }
}

public enum ThermalLevel: String, Codable, Hashable, Sendable, CaseIterable {
    case nominal = "Nominal"
    case fair = "Fair"
    case serious = "Serious"
    case critical = "Critical"
    case unknown = "Unknown"

    public init(thermalState: ProcessInfo.ThermalState) {
        switch thermalState {
        case .nominal: self = .nominal
        case .fair: self = .fair
        case .serious: self = .serious
        case .critical: self = .critical
        @unknown default: self = .unknown
        }
    }

    public var severityRank: Int {
        switch self {
        case .unknown: -1
        case .nominal: 0
        case .fair: 1
        case .serious: 2
        case .critical: 3
        }
    }
}

public enum MemoryPressureLevel: String, Codable, Hashable, Sendable, CaseIterable {
    case normal = "Normal"
    case warning = "Warning"
    case critical = "Critical"
    case unknown = "Unknown"

    public var severityRank: Int {
        switch self {
        case .unknown: -1
        case .normal: 0
        case .warning: 1
        case .critical: 2
        }
    }
}

public struct ProcessResourceSample: Hashable, Codable, Sendable {
    public let timestamp: Date
    public let pid: Int32
    public let scope: ResourceProcessScope
    public let cpuPercent: Double?
    public let residentMemoryBytes: UInt64?
    public let gcTimeSeconds: TimeInterval?
    public let diskReadBytes: UInt64?
    public let diskWriteBytes: UInt64?

    public init(
        timestamp: Date,
        pid: Int32,
        scope: ResourceProcessScope = .trackedProcess,
        cpuPercent: Double? = nil,
        residentMemoryBytes: UInt64? = nil,
        gcTimeSeconds: TimeInterval? = nil,
        diskReadBytes: UInt64? = nil,
        diskWriteBytes: UInt64? = nil
    ) {
        self.timestamp = timestamp
        self.pid = pid
        self.scope = scope
        self.cpuPercent = cpuPercent.flatMap { $0.isFinite ? max(0, $0) : nil }
        self.residentMemoryBytes = residentMemoryBytes
        self.gcTimeSeconds = gcTimeSeconds.flatMap { $0.isFinite ? max(0, $0) : nil }
        self.diskReadBytes = diskReadBytes
        self.diskWriteBytes = diskWriteBytes
    }

    public func offsetSeconds(from start: Date) -> TimeInterval {
        timestamp.timeIntervalSince(start)
    }
}

public struct MachineResourceSample: Hashable, Codable, Sendable {
    public let timestamp: Date
    public let cpuPercent: Double?
    public let memoryUsedBytes: UInt64?
    public let memoryTotalBytes: UInt64?
    public let memoryPressure: MemoryPressureLevel
    public let thermalState: ThermalLevel
    public let diskReadBytesPerSec: Double?
    public let diskWriteBytesPerSec: Double?
    public let networkRxBytesPerSec: Double?
    public let networkTxBytesPerSec: Double?

    public init(
        timestamp: Date,
        cpuPercent: Double? = nil,
        memoryUsedBytes: UInt64? = nil,
        memoryTotalBytes: UInt64? = nil,
        memoryPressure: MemoryPressureLevel = .unknown,
        thermalState: ThermalLevel = .unknown,
        diskReadBytesPerSec: Double? = nil,
        diskWriteBytesPerSec: Double? = nil,
        networkRxBytesPerSec: Double? = nil,
        networkTxBytesPerSec: Double? = nil
    ) {
        self.timestamp = timestamp
        self.cpuPercent = cpuPercent.flatMap { $0.isFinite ? max(0, $0) : nil }
        self.memoryUsedBytes = memoryUsedBytes
        self.memoryTotalBytes = memoryTotalBytes
        self.memoryPressure = memoryPressure
        self.thermalState = thermalState
        self.diskReadBytesPerSec = diskReadBytesPerSec.flatMap { $0.isFinite ? max(0, $0) : nil }
        self.diskWriteBytesPerSec = diskWriteBytesPerSec.flatMap { $0.isFinite ? max(0, $0) : nil }
        self.networkRxBytesPerSec = networkRxBytesPerSec.flatMap { $0.isFinite ? max(0, $0) : nil }
        self.networkTxBytesPerSec = networkTxBytesPerSec.flatMap { $0.isFinite ? max(0, $0) : nil }
    }

    public func offsetSeconds(from start: Date) -> TimeInterval {
        timestamp.timeIntervalSince(start)
    }

    public var memoryUsedFraction: Double? {
        guard let used = memoryUsedBytes, let total = memoryTotalBytes, total > 0 else { return nil }
        return min(1, max(0, Double(used) / Double(total)))
    }
}

public struct ResourceTimelineGap: Identifiable, Hashable, Codable, Sendable {
    public enum GapReason: String, Codable, Hashable, Sendable {
        case appClosed = "App was closed during build"
        case samplingGap = "Sampling gap"
        case processUnavailable = "Process unavailable"
    }

    public let id: String
    public let startOffset: TimeInterval
    public let endOffset: TimeInterval
    public let duration: TimeInterval
    public let reason: GapReason

    public init(
        id: String,
        startOffset: TimeInterval,
        endOffset: TimeInterval,
        reason: GapReason
    ) {
        let clampedStart = max(0, startOffset)
        let clampedEnd = max(clampedStart, endOffset)
        self.id = id
        self.startOffset = clampedStart
        self.endOffset = clampedEnd
        self.duration = clampedEnd - clampedStart
        self.reason = reason
    }
}

public struct ResourceMetricCoverageItem: Identifiable, Hashable, Sendable {
    public var id: String { label }
    public let label: String
    public let scopeLabel: String
    public let state: EvidenceState

    public init(label: String, scopeLabel: String, state: EvidenceState) {
        self.label = label
        self.scopeLabel = scopeLabel
        self.state = state
    }
}

public struct ResourceMetricCoverage: Hashable, Codable, Sendable {
    public var cpu: EvidenceState
    public var memory: EvidenceState
    public var gcTime: EvidenceState
    public var diskActivity: EvidenceState
    public var networkActivity: EvidenceState
    public var memoryPressure: EvidenceState
    public var thermalState: EvidenceState

    public init(
        cpu: EvidenceState = .missing,
        memory: EvidenceState = .missing,
        gcTime: EvidenceState = .missing,
        diskActivity: EvidenceState = .missing,
        networkActivity: EvidenceState = .missing,
        memoryPressure: EvidenceState = .missing,
        thermalState: EvidenceState = .missing
    ) {
        self.cpu = cpu
        self.memory = memory
        self.gcTime = gcTime
        self.diskActivity = diskActivity
        self.networkActivity = networkActivity
        self.memoryPressure = memoryPressure
        self.thermalState = thermalState
    }

    public var items: [ResourceMetricCoverageItem] {
        [
            ResourceMetricCoverageItem(label: "CPU", scopeLabel: "Process / machine", state: cpu),
            ResourceMetricCoverageItem(label: "Memory", scopeLabel: "RSS / machine", state: memory),
            ResourceMetricCoverageItem(label: "GC time", scopeLabel: "Process", state: gcTime),
            ResourceMetricCoverageItem(label: "Disk activity", scopeLabel: "Process / machine", state: diskActivity),
            ResourceMetricCoverageItem(label: "Network activity", scopeLabel: "Machine-wide", state: networkActivity),
            ResourceMetricCoverageItem(label: "Memory pressure", scopeLabel: "Machine-wide", state: memoryPressure),
            ResourceMetricCoverageItem(label: "Thermal state", scopeLabel: "Machine-wide", state: thermalState),
        ]
    }

    public var observedCount: Int {
        items.filter { $0.state.isObserved }.count
    }

    public var summary: String {
        "\(observedCount) of \(items.count) metrics observed"
    }

    public static func evaluate(
        processSamples: [ProcessResourceSample],
        machineSamples: [MachineResourceSample]
    ) -> ResourceMetricCoverage {
        let hasCPU = processSamples.contains { $0.cpuPercent != nil }
            || machineSamples.contains { $0.cpuPercent != nil }
        let hasMemory = processSamples.contains { $0.residentMemoryBytes != nil }
            || machineSamples.contains { $0.memoryUsedBytes != nil || $0.memoryTotalBytes != nil }
        let hasGC = processSamples.contains { $0.gcTimeSeconds != nil }
        let hasDisk = processSamples.contains { $0.diskReadBytes != nil || $0.diskWriteBytes != nil }
            || machineSamples.contains { $0.diskReadBytesPerSec != nil || $0.diskWriteBytesPerSec != nil }
        let hasNetwork = machineSamples.contains { $0.networkRxBytesPerSec != nil || $0.networkTxBytesPerSec != nil }
        let hasPressure = machineSamples.contains { $0.memoryPressure != .unknown }
        let hasThermal = machineSamples.contains { $0.thermalState != .unknown }

        return ResourceMetricCoverage(
            cpu: hasCPU ? .observed : .missing,
            memory: hasMemory ? .observed : .missing,
            gcTime: hasGC ? .observed : .missing,
            diskActivity: hasDisk ? .observed : .missing,
            networkActivity: hasNetwork ? .observed : .missing,
            memoryPressure: hasPressure ? .observed : .missing,
            thermalState: hasThermal ? .observed : .missing
        )
    }
}

public struct ResourceTimeline: Hashable, Codable, Sendable {
    public let runStartedAt: Date
    public let runDuration: TimeInterval
    public let samplingInterval: TimeInterval
    public let processScope: ResourceProcessScope?
    public let processSamples: [ProcessResourceSample]
    public let machineSamples: [MachineResourceSample]
    public let gaps: [ResourceTimelineGap]
    public let coverage: ResourceMetricCoverage

    public init(
        runStartedAt: Date,
        runDuration: TimeInterval,
        samplingInterval: TimeInterval,
        processScope: ResourceProcessScope?,
        processSamples: [ProcessResourceSample],
        machineSamples: [MachineResourceSample],
        gaps: [ResourceTimelineGap],
        coverage: ResourceMetricCoverage
    ) {
        self.runStartedAt = runStartedAt
        self.runDuration = max(0, runDuration)
        self.samplingInterval = max(0.05, samplingInterval)
        self.processScope = processScope
        self.processSamples = processSamples
        self.machineSamples = machineSamples
        self.gaps = gaps
        self.coverage = coverage
    }

    public static func align(
        to run: BuildRecord,
        processSamples: [ProcessResourceSample],
        machineSamples: [MachineResourceSample],
        samplingInterval: TimeInterval
    ) -> ResourceTimeline {
        let duration = run.duration.isFinite ? max(0, run.duration) : 0
        let interval = samplingInterval.isFinite ? max(0.05, samplingInterval) : 0.5
        let runStart = run.startedAt
        let runEnd = runStart.addingTimeInterval(duration)

        // Strictly reject machine-wide samples from process-scoped series.
        let alignedProcess = processSamples
            .filter { $0.scope.isProcessScoped && $0.timestamp >= runStart && $0.timestamp <= runEnd }
            .sorted { $0.timestamp < $1.timestamp }

        let alignedMachine = machineSamples
            .filter { $0.timestamp >= runStart && $0.timestamp <= runEnd }
            .sorted { $0.timestamp < $1.timestamp }

        let scope: ResourceProcessScope?
        if alignedProcess.isEmpty {
            scope = nil
        } else if alignedProcess.contains(where: { $0.scope == .gradleDaemon }) {
            scope = .gradleDaemon
        } else {
            scope = alignedProcess.first?.scope
        }

        let gaps = detectGaps(
            runStart: runStart,
            duration: duration,
            samplingInterval: interval,
            processSamples: alignedProcess,
            machineSamples: alignedMachine
        )

        let coverage = ResourceMetricCoverage.evaluate(
            processSamples: alignedProcess,
            machineSamples: alignedMachine
        )

        return ResourceTimeline(
            runStartedAt: runStart,
            runDuration: duration,
            samplingInterval: interval,
            processScope: scope,
            processSamples: alignedProcess,
            machineSamples: alignedMachine,
            gaps: gaps,
            coverage: coverage
        )
    }

    private static func detectGaps(
        runStart: Date,
        duration: TimeInterval,
        samplingInterval: TimeInterval,
        processSamples: [ProcessResourceSample],
        machineSamples: [MachineResourceSample]
    ) -> [ResourceTimelineGap] {
        guard duration > 0 else { return [] }

        if processSamples.isEmpty && machineSamples.isEmpty {
            return [
                ResourceTimelineGap(
                    id: "app-closed-0",
                    startOffset: 0,
                    endOffset: duration,
                    reason: .appClosed
                )
            ]
        }

        let threshold = 2.5 * samplingInterval
        let offsets = (processSamples.map { $0.offsetSeconds(from: runStart) }
            + machineSamples.map { $0.offsetSeconds(from: runStart) })
            .map { min(duration, max(0, $0)) }
            .sorted()

        var gaps: [ResourceTimelineGap] = []
        var gapIndex = 0

        if let first = offsets.first, first > threshold {
            gaps.append(
                ResourceTimelineGap(
                    id: "sampling-gap-\(gapIndex)",
                    startOffset: 0,
                    endOffset: first,
                    reason: .samplingGap
                )
            )
            gapIndex += 1
        }

        for index in 1..<offsets.count {
            let previous = offsets[index - 1]
            let current = offsets[index]
            if current - previous > threshold {
                gaps.append(
                    ResourceTimelineGap(
                        id: "sampling-gap-\(gapIndex)",
                        startOffset: previous,
                        endOffset: current,
                        reason: .samplingGap
                    )
                )
                gapIndex += 1
            }
        }

        if let last = offsets.last, duration - last > threshold {
            gaps.append(
                ResourceTimelineGap(
                    id: "sampling-gap-\(gapIndex)",
                    startOffset: last,
                    endOffset: duration,
                    reason: .samplingGap
                )
            )
        }

        if processSamples.isEmpty && !machineSamples.isEmpty {
            gaps.append(
                ResourceTimelineGap(
                    id: "process-unavailable-0",
                    startOffset: 0,
                    endOffset: duration,
                    reason: .processUnavailable
                )
            )
        }

        return gaps
    }

    public var hasAnySamples: Bool {
        !processSamples.isEmpty || !machineSamples.isEmpty
    }

    public var isAppClosedMissing: Bool {
        !hasAnySamples && gaps.contains { $0.reason == .appClosed }
    }

    public var isProcessUnavailable: Bool {
        processSamples.isEmpty && !machineSamples.isEmpty
    }

    public var samplingGaps: [ResourceTimelineGap] {
        gaps.filter { $0.reason == .samplingGap }
    }

    public var totalSamplingGapDuration: TimeInterval {
        gaps
            .filter { $0.reason == .samplingGap || $0.reason == .appClosed }
            .reduce(0) { $0 + $1.duration }
    }

    public var peakProcessCPUPercent: Double? {
        processSamples.compactMap(\.cpuPercent).max()
    }

    public var peakProcessMemoryBytes: UInt64? {
        processSamples.compactMap(\.residentMemoryBytes).max()
    }

    public var peakProcessGCTimeSeconds: TimeInterval? {
        processSamples.compactMap(\.gcTimeSeconds).max()
    }

    public var processDiskReadDeltaBytes: UInt64? {
        let values = processSamples.compactMap(\.diskReadBytes)
        guard values.count >= 2, let first = values.first, let last = values.last, last >= first else {
            return nil
        }
        return last - first
    }

    public var processDiskWriteDeltaBytes: UInt64? {
        let values = processSamples.compactMap(\.diskWriteBytes)
        guard values.count >= 2, let first = values.first, let last = values.last, last >= first else {
            return nil
        }
        return last - first
    }

    public var peakMachineCPUPercent: Double? {
        machineSamples.compactMap(\.cpuPercent).max()
    }

    public var peakMachineMemoryUsedBytes: UInt64? {
        machineSamples.compactMap(\.memoryUsedBytes).max()
    }

    public var machineMemoryTotalBytes: UInt64? {
        machineSamples.compactMap(\.memoryTotalBytes).first
    }

    public var peakMemoryPressure: MemoryPressureLevel {
        machineSamples.map(\.memoryPressure).max { $0.severityRank < $1.severityRank } ?? .unknown
    }

    public var peakThermalState: ThermalLevel {
        machineSamples.map(\.thermalState).max { $0.severityRank < $1.severityRank } ?? .unknown
    }

    public var peakNetworkRxBytesPerSec: Double? {
        machineSamples.compactMap(\.networkRxBytesPerSec).max()
    }

    public var peakNetworkTxBytesPerSec: Double? {
        machineSamples.compactMap(\.networkTxBytesPerSec).max()
    }
}
