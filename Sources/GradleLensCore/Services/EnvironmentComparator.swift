import Foundation

public enum EnvironmentField: String, CaseIterable, Hashable, Sendable, Identifiable {
    case osName
    case osVersion
    case architecture
    case gradleVersion
    case jdkVersion
    case maxHeapBytes
    case initialHeapBytes
    case maxWorkers
    case parallel
    case buildCacheEnabled
    case configurationCacheEnabled
    case daemonReused
    case daemonAgeSeconds

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .osName: "Operating system"
        case .osVersion: "OS version"
        case .architecture: "Architecture"
        case .gradleVersion: "Gradle version"
        case .jdkVersion: "JDK version"
        case .maxHeapBytes: "Max heap (-Xmx)"
        case .initialHeapBytes: "Initial heap (-Xms)"
        case .maxWorkers: "Max workers"
        case .parallel: "Parallel execution"
        case .buildCacheEnabled: "Build cache"
        case .configurationCacheEnabled: "Configuration cache"
        case .daemonReused: "Daemon reuse"
        case .daemonAgeSeconds: "Daemon age"
        }
    }

    public func formattedValue(in snapshot: EnvironmentSnapshot) -> String? {
        switch self {
        case .osName: snapshot.osName
        case .osVersion: snapshot.osVersion
        case .architecture: snapshot.architecture
        case .gradleVersion: snapshot.gradleVersion
        case .jdkVersion: snapshot.jdkVersion
        case .maxHeapBytes: snapshot.maxHeapBytes.map(Self.formatHeapBytes)
        case .initialHeapBytes: snapshot.initialHeapBytes.map(Self.formatHeapBytes)
        case .maxWorkers: snapshot.maxWorkers.map { "\($0)" }
        case .parallel: snapshot.parallel.map { $0 ? "Enabled" : "Disabled" }
        case .buildCacheEnabled: snapshot.buildCacheEnabled.map { $0 ? "Enabled" : "Disabled" }
        case .configurationCacheEnabled: snapshot.configurationCacheEnabled.map { $0 ? "Enabled" : "Disabled" }
        case .daemonReused: snapshot.daemonReused.map { $0 ? "Reused" : "Fresh daemon" }
        case .daemonAgeSeconds: snapshot.daemonAgeSeconds.map { DurationFormat.display($0) }
        }
    }

    static func formatHeapBytes(_ bytes: Int64) -> String {
        let kib: Int64 = 1024
        let mib = kib * 1024
        let gib = mib * 1024
        if bytes % gib == 0 {
            return "\(bytes / gib) GB"
        }
        if bytes % mib == 0 {
            return "\(bytes / mib) MB"
        }
        if bytes % kib == 0 {
            return "\(bytes / kib) KB"
        }
        return "\(bytes) B"
    }
}

public enum EnvironmentChangeStatus: String, Hashable, Sendable {
    case changed
    case unchanged
    case unobservedOnBaseline
    case unobservedOnCandidate
    case unobservedOnBoth
}

public struct EnvironmentDiffRow: Hashable, Sendable, Identifiable {
    public var id: EnvironmentField { field }
    public let field: EnvironmentField
    public let baselineValue: String?
    public let candidateValue: String?
    public let status: EnvironmentChangeStatus

    public init(
        field: EnvironmentField,
        baselineValue: String?,
        candidateValue: String?,
        status: EnvironmentChangeStatus
    ) {
        self.field = field
        self.baselineValue = baselineValue
        self.candidateValue = candidateValue
        self.status = status
    }
}

public struct EnvironmentComparison: Hashable, Sendable {
    public let rows: [EnvironmentDiffRow]

    public init(rows: [EnvironmentDiffRow]) {
        self.rows = rows
    }

    public var differences: [EnvironmentDiffRow] {
        rows.filter { $0.status == .changed }
    }

    public var unchanged: [EnvironmentDiffRow] {
        rows.filter { $0.status == .unchanged }
    }

    public var partiallyObserved: [EnvironmentDiffRow] {
        rows.filter { $0.status == .unobservedOnBaseline || $0.status == .unobservedOnCandidate }
    }

    public var unobservedFields: [EnvironmentField] {
        rows.filter { $0.status == .unobservedOnBoth }.map(\.field)
    }

    public var hasConfirmedDifferences: Bool {
        !differences.isEmpty
    }

    public var observedInBothCount: Int {
        rows.count { $0.status == .changed || $0.status == .unchanged }
    }

    public var coverageSummary: String {
        "\(observedInBothCount) of \(rows.count) environment fields observed in both runs"
    }
}

public struct EnvironmentComparator: Sendable {
    public init() {}

    public func compare(baseline: EnvironmentSnapshot, candidate: EnvironmentSnapshot) -> EnvironmentComparison {
        let left = baseline.validated()
        let right = candidate.validated()
        let rows = EnvironmentField.allCases.map { field in
            makeRow(for: field, baseline: left, candidate: right)
        }
        return EnvironmentComparison(rows: rows)
    }

    public func compare(baseline: BuildRecord, candidate: BuildRecord) -> EnvironmentComparison {
        compare(
            baseline: EnvironmentSnapshot.from(record: baseline),
            candidate: EnvironmentSnapshot.from(record: candidate)
        )
    }

    private func makeRow(
        for field: EnvironmentField,
        baseline: EnvironmentSnapshot,
        candidate: EnvironmentSnapshot
    ) -> EnvironmentDiffRow {
        let lhs = field.formattedValue(in: baseline)
        let rhs = field.formattedValue(in: candidate)
        let status: EnvironmentChangeStatus
        switch (lhs, rhs) {
        case (nil, nil):
            status = .unobservedOnBoth
        case (nil, _):
            status = .unobservedOnBaseline
        case (_, nil):
            status = .unobservedOnCandidate
        case let (leftValue?, rightValue?):
            status = equalValues(for: field, baseline: baseline, candidate: candidate, lhs: leftValue, rhs: rightValue)
                ? .unchanged
                : .changed
        }
        return EnvironmentDiffRow(field: field, baselineValue: lhs, candidateValue: rhs, status: status)
    }

    private func equalValues(
        for field: EnvironmentField,
        baseline: EnvironmentSnapshot,
        candidate: EnvironmentSnapshot,
        lhs: String,
        rhs: String
    ) -> Bool {
        switch field {
        case .maxHeapBytes: baseline.maxHeapBytes == candidate.maxHeapBytes
        case .initialHeapBytes: baseline.initialHeapBytes == candidate.initialHeapBytes
        case .maxWorkers: baseline.maxWorkers == candidate.maxWorkers
        case .parallel: baseline.parallel == candidate.parallel
        case .buildCacheEnabled: baseline.buildCacheEnabled == candidate.buildCacheEnabled
        case .configurationCacheEnabled: baseline.configurationCacheEnabled == candidate.configurationCacheEnabled
        case .daemonReused: baseline.daemonReused == candidate.daemonReused
        case .daemonAgeSeconds: baseline.daemonAgeSeconds == candidate.daemonAgeSeconds
        default: lhs == rhs
        }
    }
}
