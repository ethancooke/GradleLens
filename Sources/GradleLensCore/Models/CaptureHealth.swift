import Foundation

public enum RecoveryActionKind: String, Sendable, Hashable {
    case openSettings
    case manageProjects
    case captureRun
    case inspectOutput
}

public struct RecoveryAction: Sendable, Hashable {
    public let kind: RecoveryActionKind
    public let title: String
    public let detail: String

    public init(kind: RecoveryActionKind, title: String, detail: String) {
        self.kind = kind
        self.title = title
        self.detail = detail
    }
}

public struct CoverageItem: Sendable, Identifiable, Hashable {
    public enum Domain: String, Sendable, CaseIterable, Hashable {
        case clientTiming = "Client timing & exit"
        case tasks = "Task execution"
        case trace = "Input & script trace"
        case configuration = "Configuration timing"
        case tests = "Live test events"
        case dependencies = "Dependency graph"
    }

    public let domain: Domain
    public let state: EvidenceState
    public let note: String

    public var id: Domain { domain }

    public init(domain: Domain, state: EvidenceState, note: String) {
        self.domain = domain
        self.state = state
        self.note = note
    }
}

public struct RunCoverageSummary: Sendable, Hashable {
    public let source: ReportSource?
    public let sourceLabel: String
    public let timingSourceLabel: String
    public let collectorVersion: String?
    public let collectorVersionLabel: String
    public let items: [CoverageItem]
    public let recoveryAction: RecoveryAction?

    public var observedItems: [CoverageItem] { items.filter { $0.state == .observed } }
    public var emptyItems: [CoverageItem] { items.filter { $0.state == .empty } }
    public var partialItems: [CoverageItem] { items.filter { $0.state == .partial } }
    public var disabledItems: [CoverageItem] { items.filter { $0.state == .disabled } }
    public var missingItems: [CoverageItem] { items.filter { $0.state == .missing } }

    public var hasGaps: Bool {
        !partialItems.isEmpty || !disabledItems.isEmpty || !missingItems.isEmpty
    }

    public var compactSummary: String {
        var parts: [String] = []
        if !observedItems.isEmpty { parts.append("\(observedItems.count) observed") }
        if !emptyItems.isEmpty { parts.append("\(emptyItems.count) empty") }
        if !partialItems.isEmpty { parts.append("\(partialItems.count) partial") }
        if !disabledItems.isEmpty { parts.append("\(disabledItems.count) disabled") }
        if !missingItems.isEmpty { parts.append("\(missingItems.count) missing") }
        return parts.joined(separator: " · ")
    }

    public func item(for domain: CoverageItem.Domain) -> CoverageItem? {
        items.first { $0.domain == domain }
    }

    public init(record: BuildRecord) {
        let context = record.context
        let coverage = context.effectiveCoverage
        let resolvedSource = context.reportSource
        source = resolvedSource
        sourceLabel = resolvedSource?.rawValue ?? "Unknown source"
        timingSourceLabel = context.basis.rawValue
        collectorVersion = context.collectorVersion
        if let version = context.collectorVersion {
            collectorVersionLabel = version
        } else if resolvedSource?.isCurrentCapture == true {
            collectorVersionLabel = "Unrecorded (pre-0.2)"
        } else {
            collectorVersionLabel = "Not applicable"
        }

        let builtItems: [CoverageItem] = [
            CoverageItem(
                domain: .clientTiming,
                state: coverage.clientTiming,
                note: Self.clientNote(state: coverage.clientTiming, source: resolvedSource)
            ),
            CoverageItem(
                domain: .tasks,
                state: coverage.tasks,
                note: Self.tasksNote(state: coverage.tasks, record: record)
            ),
            CoverageItem(
                domain: .trace,
                state: coverage.trace,
                note: Self.traceNote(state: coverage.trace, source: resolvedSource)
            ),
            CoverageItem(
                domain: .configuration,
                state: coverage.configuration,
                note: Self.configurationNote(state: coverage.configuration, source: resolvedSource)
            ),
            CoverageItem(
                domain: .tests,
                state: coverage.tests,
                note: Self.testsNote(state: coverage.tests)
            ),
            CoverageItem(
                domain: .dependencies,
                state: coverage.dependencies,
                note: Self.dependenciesNote(state: coverage.dependencies)
            ),
        ]
        items = builtItems
        recoveryAction = Self.resolveRecoveryAction(
            record: record,
            source: resolvedSource,
            coverage: coverage,
            hasPartialDomain: builtItems.contains { $0.state == .partial }
        )
    }

    private static func clientNote(state: EvidenceState, source: ReportSource?) -> String {
        switch state {
        case .observed:
            "Wrapper start/end elapsed time and exit code were recorded."
        case .partial:
            "Client exit code disagrees with Gradle work outcome. Check the original build output."
        case .empty:
            "Client wrapper ran without recording elapsed time or exit code."
        case .disabled:
            "Client timing was disabled for this invocation."
        case .missing:
            switch source {
            case .automatic:
                "Not available in automatic task-only capture. Use Capture a run for client timing and exit code."
            case .legacyScan:
                "Legacy scan format does not record client wrapper timing or exit code."
            case .profileHTML:
                "Gradle HTML profiles do not record client wrapper timing or exit code."
            case .launcher, nil:
                "No client wrapper timing or exit code was recorded."
            }
        }
    }

    private static func tasksNote(state: EvidenceState, record: BuildRecord) -> String {
        switch state {
        case .observed:
            "Task outcomes and durations were recorded."
        case .empty:
            if record.context.flags.contains("dry run") {
                "Dry run recorded zero executed tasks."
            } else if record.outcome == .failed {
                "Build failed before any tasks ran."
            } else {
                "Observer ran and recorded zero tasks."
            }
        case .partial:
            if record.outcome == .succeeded && !record.context.failedTasks.isEmpty {
                "Recorded outcome conflicts with failed tasks. Check the original build output."
            } else if record.context.basis == .unavailable && record.outcome == .succeeded {
                "Succeeded run reported zero tasks without --dry-run."
            } else {
                "Task observation was incomplete or hit a listener error."
            }
        case .disabled:
            "Task observation was disabled for this invocation."
        case .missing:
            "No task execution events were recorded."
        }
    }

    private static func traceNote(state: EvidenceState, source: ReportSource?) -> String {
        switch state {
        case .observed:
            "Filtered project property names and script fingerprints were recorded."
        case .empty:
            "Tracing ran and found no matching project properties or scripts."
        case .partial:
            "Tracing started but was incomplete (missing script or property section)."
        case .disabled:
            "Disabled for this run. Enable tracing (--explain) in Capture a run to compare options and script fingerprints."
        case .missing:
            source == .launcher
                ? "Trace metadata is unavailable for this older launcher capture."
                : "Input and script tracing is not recorded by this report source."
        }
    }

    private static func configurationNote(state: EvidenceState, source: ReportSource?) -> String {
        switch state {
        case .observed:
            source == .profileHTML
                ? "Phase or per-project configuration timings were parsed from the HTML profile."
                : "Configuration timings were recorded."
        case .empty:
            "Configuration observer ran and recorded zero entries."
        case .partial:
            "Configuration timing was incomplete."
        case .disabled:
            "Configuration timing capture was disabled."
        case .missing:
            "Not yet captured in automatic or launcher JSON reports. Use Gradle --profile for phase totals."
        }
    }

    private static func testsNote(state: EvidenceState) -> String {
        switch state {
        case .observed:
            "Live test execution events were recorded."
        case .empty:
            "Test observer ran and recorded zero tests."
        case .partial:
            "Test event observation was incomplete."
        case .disabled:
            "Live test capture was disabled."
        case .missing:
            "Not yet captured in stored run reports. Inspect a JUnit XML file separately if needed."
        }
    }

    private static func dependenciesNote(state: EvidenceState) -> String {
        switch state {
        case .observed:
            "Resolved dependency graph data was recorded."
        case .empty:
            "Dependency observer ran and recorded zero resolved edges."
        case .partial:
            "Dependency graph observation was incomplete."
        case .disabled:
            "Dependency capture was disabled."
        case .missing:
            "Not yet captured in stored run reports."
        }
    }

    private static func resolveRecoveryAction(
        record: BuildRecord,
        source: ReportSource?,
        coverage: EvidenceCoverage,
        hasPartialDomain: Bool
    ) -> RecoveryAction? {
        if record.context.partial || hasPartialDomain {
            return RecoveryAction(
                kind: .inspectOutput,
                title: "Inspect original build output",
                detail: "Evidence is incomplete or conflicting. Open the console log or JUnit XML to verify what happened."
            )
        }
        if source == .legacyScan {
            return RecoveryAction(
                kind: .openSettings,
                title: "Update helper in Settings",
                detail: "Legacy scans can carry stale timing and lack run identity. Update the helper in Settings or use Capture a run."
            )
        }
        if source == .profileHTML {
            return RecoveryAction(
                kind: .captureRun,
                title: "Use Capture a run",
                detail: "HTML profiles lack run identity, client exit status, and matched baselines. Use Capture a run for full comparisons."
            )
        }
        if record.outcome == .unknown {
            return RecoveryAction(
                kind: .inspectOutput,
                title: "Inspect original build output",
                detail: "No reliable final outcome was recorded. Review the original build log to confirm success or failure."
            )
        }
        if source == .automatic && coverage.clientTiming == .missing {
            return RecoveryAction(
                kind: .captureRun,
                title: "Capture a run for client timing",
                detail: "Run through Capture a run when you need client elapsed time, exit status, or script tracing."
            )
        }
        if source == .launcher && coverage.trace == .disabled {
            return RecoveryAction(
                kind: .captureRun,
                title: "Enable tracing in Capture a run",
                detail: "Enable --explain in Capture a run for both builds to record filtered property names and script fingerprints."
            )
        }
        if source == .launcher && coverage.trace == .missing {
            return RecoveryAction(
                kind: .captureRun,
                title: "Re-run with tracing enabled",
                detail: "This older launcher capture has no trace metadata. Use Capture a run with tracing enabled for option and script comparisons."
            )
        }
        if source == nil {
            return RecoveryAction(
                kind: .inspectOutput,
                title: "Inspect original build output",
                detail: "The report source could not be determined. Check the original build report or re-capture the run."
            )
        }
        return nil
    }
}

public enum RuntimeCompatibilityStatus: String, Sendable, Hashable {
    case compatible = "Compatible (Java 21+)"
    case incompatibleJVM = "Incompatible daemon JVM"
    case unknownJVM = "Daemon JVM unknown"
    case helperUnavailable = "Helper unavailable"
    case helperDamaged = "Helper needs repair"
    case excluded = "Project excluded"
}

public struct RuntimeCompatibility: Sendable, Hashable {
    public static let minimumSupportedJavaMajor = 21

    public let status: RuntimeCompatibilityStatus
    public let observedJVM: String?
    public let observedJVMMajor: Int?
    public let minimumJavaMajor: Int
    public let title: String
    public let detail: String
    public let recoveryAction: RecoveryAction?

    public init(
        status: RuntimeCompatibilityStatus,
        observedJVM: String? = nil,
        observedJVMMajor: Int? = nil,
        minimumJavaMajor: Int = Self.minimumSupportedJavaMajor,
        title: String,
        detail: String,
        recoveryAction: RecoveryAction? = nil
    ) {
        self.status = status
        self.observedJVM = observedJVM
        self.observedJVMMajor = observedJVMMajor
        self.minimumJavaMajor = minimumJavaMajor
        self.title = title
        self.detail = detail
        self.recoveryAction = recoveryAction
    }

    public static func parseJavaMajor(_ version: String?) -> Int? {
        guard let trimmed = version?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(whereSeparator: { $0 == "." || $0 == "-" || $0 == "+" || $0 == "_" })
        guard let first = parts.first, let primary = Int(first) else { return nil }
        if primary == 1, parts.count > 1, let legacyMajor = Int(parts[1]) {
            return legacyMajor > 0 ? legacyMajor : nil
        }
        return primary > 0 ? primary : nil
    }

    static func evaluate(
        status: CaptureInstallStatus?,
        included: Bool,
        observedJVM: String?,
        review: Bool
    ) -> RuntimeCompatibility {
        let major = parseJavaMajor(observedJVM)
        let requirementNote = "The bundled collector requires a Gradle daemon running on Java \(minimumSupportedJavaMajor)+ and skips capture safely (preserving build outcomes) on older daemon JVMs or when the collector JAR is missing or damaged."

        func action(_ kind: RecoveryActionKind, _ title: String, _ detail: String) -> RecoveryAction? {
            review ? nil : RecoveryAction(kind: kind, title: title, detail: detail)
        }

        if status?.installed != true {
            return RuntimeCompatibility(
                status: .helperUnavailable,
                observedJVM: observedJVM,
                observedJVMMajor: major,
                title: "Helper not installed",
                detail: "\(requirementNote) Install the optional helper in Settings to record ordinary builds, or use Capture a run.",
                recoveryAction: action(
                    .openSettings,
                    "Open Settings",
                    "Install the optional helper in Settings to record ordinary builds, or use Capture a run."
                )
            )
        }
        if status?.interrupted == true {
            let reason = status?.conflict ?? "The collector JAR or bootstrap script is missing or incomplete."
            return RuntimeCompatibility(
                status: .helperDamaged,
                observedJVM: observedJVM,
                observedJVMMajor: major,
                title: "Helper incomplete or interrupted",
                detail: "\(reason) Capture is skipped safely so builds keep working until you repair the helper in Settings.",
                recoveryAction: action(
                    .openSettings,
                    "Repair helper in Settings",
                    "\(reason) Repair or reinstall the helper in Settings."
                )
            )
        }
        if status?.legacy == true {
            return RuntimeCompatibility(
                status: .helperDamaged,
                observedJVM: observedJVM,
                observedJVMMajor: major,
                title: "Helper update required",
                detail: "A recognized older helper is installed. Update it in Settings so the Java \(minimumSupportedJavaMajor)+ compatibility guard and current collector are active.",
                recoveryAction: action(
                    .openSettings,
                    "Update helper in Settings",
                    "Update the recognized older helper in Settings before recording new builds."
                )
            )
        }
        if status?.matchesBundled != true {
            let reason = status?.conflict ?? "The installed helper or collector JAR differs from the bundled copy."
            return RuntimeCompatibility(
                status: .helperDamaged,
                observedJVM: observedJVM,
                observedJVMMajor: major,
                title: "Helper modified or damaged",
                detail: "\(reason) Capture is skipped safely if the JAR is damaged; review or reinstall the helper in Settings.",
                recoveryAction: action(
                    .openSettings,
                    "Review helper in Settings",
                    "\(reason) Review or reinstall the helper in Settings."
                )
            )
        }
        if !included {
            return RuntimeCompatibility(
                status: .excluded,
                observedJVM: observedJVM,
                observedJVMMajor: major,
                title: "Project not included",
                detail: "Automatic capture is skipped for excluded projects so unrelated builds stay unaffected. Include this project in Manage projects to enable automatic capture.",
                recoveryAction: action(
                    .manageProjects,
                    "Manage projects",
                    "Include this project in Manage projects if you want automatic capture."
                )
            )
        }
        guard let major else {
            return RuntimeCompatibility(
                status: .unknownJVM,
                observedJVM: nil,
                observedJVMMajor: nil,
                title: "Daemon JVM unknown",
                detail: "No daemon JVM version has been observed yet. GradleLens does not guess the daemon JVM from this app or PATH. \(requirementNote) Run ./gradlew --version in the project directory to check the daemon JVM, or verify org.gradle.java.home.",
                recoveryAction: action(
                    .captureRun,
                    "Capture a run",
                    "Run ./gradlew --version to check the daemon JVM (or verify org.gradle.java.home), or test a single invocation with Capture a run."
                )
            )
        }
        if major < minimumSupportedJavaMajor {
            let display = observedJVM ?? "\(major)"
            return RuntimeCompatibility(
                status: .incompatibleJVM,
                observedJVM: observedJVM,
                observedJVMMajor: major,
                title: "Daemon JVM Java \(major) is incompatible",
                detail: "The latest captured run reported JVM \(display). \(requirementNote) Switch the Gradle daemon JVM to Java \(minimumSupportedJavaMajor)+ or verify org.gradle.java.home, then confirm with ./gradlew --version.",
                recoveryAction: action(
                    .inspectOutput,
                    "Switch daemon JVM to Java \(minimumSupportedJavaMajor)+",
                    "Switch the Gradle daemon JVM to Java \(minimumSupportedJavaMajor)+ or verify org.gradle.java.home, then confirm with ./gradlew --version."
                )
            )
        }
        let display = observedJVM ?? "\(major)"
        return RuntimeCompatibility(
            status: .compatible,
            observedJVM: observedJVM,
            observedJVMMajor: major,
            title: "Compatible daemon JVM (Java \(major))",
            detail: "The latest captured run reported JVM \(display). \(requirementNote)",
            recoveryAction: nil
        )
    }
}

public struct CaptureHealth: Sendable {
    public enum State: String, Sendable {
        case review = "Review mode"
        case missing = "Project unavailable"
        case off = "Automatic capture off"
        case outdated = "Update helper"
        case modified = "Check helper"
        case scope = "Check project list"
        case configured = "Automatic capture configured"
    }

    public let state: State
    public let latest: BuildRecord?
    public let latestSource: ReportSource?
    public let latestCollectorVersion: String?
    public let latestCoverage: RunCoverageSummary?
    public let lastTaskReport: BuildRecord?
    public let partialCount: Int
    public let issues: [String]
    public let guidance: String
    public let recoveryAction: RecoveryAction?
    public let compatibility: RuntimeCompatibility
    public let wrapper: String?
    public let tested: Bool
    public var needsAttention: Bool {
        !issues.isEmpty || latest?.context.partial == true || [.missing, .scope, .modified, .outdated].contains(state)
            || (latest != nil && !tested) || (state == .configured && lastTaskReport == nil)
            || compatibility.status == .incompatibleJVM
            || compatibility.status == .helperDamaged
    }

    public init(history: [BuildRecord], status: CaptureInstallStatus?, included: Bool, wrapper: String?,
                missing: Bool, review: Bool, issues: [String]) {
        self.issues = issues
        self.wrapper = wrapper
        let captures = history.filter { $0.context.reportSource?.isCurrentCapture == true }
        let latestRecord = captures.max { $0.startedAt < $1.startedAt }
        latest = latestRecord
        latestSource = latestRecord?.context.reportSource
        latestCollectorVersion = latestRecord?.context.collectorVersion
        let coverage = latestRecord.map(RunCoverageSummary.init)
        latestCoverage = coverage
        let taskReport = captures.filter { $0.context.reportSource == .automatic }.max { $0.startedAt < $1.startedAt }
        lastTaskReport = taskReport
        partialCount = captures.filter(\.context.partial).count
        let versions = ["9.7.0", "9.7.1", "9.8.2"]
        tested = versions.contains(latestRecord?.gradleVersion ?? "") && RuntimeCompatibility.parseJavaMajor(latestRecord?.context.jdk) == 21
        let compat = RuntimeCompatibility.evaluate(
            status: status,
            included: included,
            observedJVM: latestRecord?.context.jdk,
            review: review
        )
        compatibility = compat
        if review {
            state = .review
            guidance = "History is in memory. Relaunch normally to manage automatic capture."
            recoveryAction = nil
        } else if missing {
            state = .missing
            guidance = "Restore the project folder or open the root at its new location."
            recoveryAction = RecoveryAction(
                kind: .manageProjects,
                title: "Manage projects",
                detail: "Restore the project folder or open it at its new location."
            )
        } else if status?.installed != true {
            state = .off
            guidance = "Use Capture a run for client timing, or install the optional helper in Settings to record ordinary builds."
            recoveryAction = RecoveryAction(
                kind: .openSettings,
                title: "Open Settings",
                detail: "Install the optional helper in Settings to record ordinary builds, or use Capture a run for client timing."
            )
        } else if status?.legacy == true {
            state = .outdated
            guidance = "Update the recognized older helper in Settings before recording new builds."
            recoveryAction = RecoveryAction(
                kind: .openSettings,
                title: "Update helper in Settings",
                detail: "Update the recognized older helper in Settings before recording new builds."
            )
        } else if status?.interrupted == true {
            state = .outdated
            let message = status?.conflict ?? "A previous helper install or update was interrupted. Repair it in Settings."
            guidance = message
            recoveryAction = RecoveryAction(
                kind: .openSettings,
                title: "Repair helper in Settings",
                detail: message
            )
        } else if status?.matchesBundled != true {
            state = .modified
            let message = status?.conflict ?? "The helper differs from this app. Review the file in Finder through Settings."
            guidance = message
            recoveryAction = RecoveryAction(
                kind: .openSettings,
                title: "Review helper in Settings",
                detail: message
            )
        } else if !included {
            state = .scope
            guidance = "The project list could not be confirmed. Check permissions and apply your selection in Manage projects."
            recoveryAction = RecoveryAction(
                kind: .manageProjects,
                title: "Manage projects",
                detail: "Check permissions and apply your selection in Manage projects."
            )
        } else {
            state = .configured
            if compat.status == .incompatibleJVM {
                guidance = "The bundled collector requires a Gradle daemon on Java 21+. The latest captured run reported JVM \(compat.observedJVM ?? "below 21"), so automatic capture is skipped safely without altering build outcomes."
            } else {
                guidance = "The bundled helper and project list match. If a build is missing, check the IDE and terminal use this Gradle home and the same project root."
            }
            if !issues.isEmpty {
                recoveryAction = RecoveryAction(
                    kind: .inspectOutput,
                    title: "Review import issues",
                    detail: "Unsupported or malformed reports were skipped without changing saved history."
                )
            } else if latestRecord?.context.partial == true {
                recoveryAction = RecoveryAction(
                    kind: .inspectOutput,
                    title: "Inspect original build output",
                    detail: "The latest capture is incomplete or conflicting. Check the original build output."
                )
            } else if compat.status == .incompatibleJVM {
                recoveryAction = compat.recoveryAction
            } else if taskReport == nil {
                recoveryAction = RecoveryAction(
                    kind: .captureRun,
                    title: "Capture a run",
                    detail: "No task-only report yet. Run an ordinary build using this Gradle home, then check again."
                )
            } else {
                recoveryAction = coverage?.recoveryAction
            }
        }
    }
}
