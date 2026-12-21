import Foundation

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
    public let lastTaskReport: BuildRecord?
    public let partialCount: Int
    public let issues: [String]
    public let guidance: String
    public let wrapper: String?
    public let tested: Bool
    public var needsAttention: Bool {
        !issues.isEmpty || latest?.context.partial == true || [.missing, .scope, .modified, .outdated].contains(state)
            || (latest != nil && !tested) || (state == .configured && lastTaskReport == nil)
    }

    public init(history: [BuildRecord], status: CaptureInstallStatus?, included: Bool, wrapper: String?,
                missing: Bool, review: Bool, issues: [String]) {
        self.issues = issues
        self.wrapper = wrapper
        let captures = history.filter { $0.context.reportSource?.isCurrentCapture == true }
        latest = captures.max { $0.startedAt < $1.startedAt }
        lastTaskReport = captures.filter { $0.context.reportSource == .automatic }.max { $0.startedAt < $1.startedAt }
        partialCount = captures.filter(\.context.partial).count
        let versions = ["9.7.0", "9.7.1", "9.8.2"]
        tested = versions.contains(latest?.gradleVersion ?? "") && latest?.context.jdk?.split(separator: ".").first == "21"
        if review {
            state = .review
            guidance = "History is in memory. Relaunch normally to manage automatic capture."
        } else if missing {
            state = .missing
            guidance = "Restore the project folder or open the root at its new location."
        } else if status?.installed != true {
            state = .off
            guidance = "Use Capture a run for client timing, or install the optional helper in Settings to record ordinary builds."
        } else if status?.legacy == true {
            state = .outdated
            guidance = "Update the recognized older helper in Settings before recording new builds."
        } else if status?.matchesBundled != true {
            state = .modified
            guidance = "The helper differs from this app. Review the file in Finder through Settings."
        } else if !included {
            state = .scope
            guidance = "The project list could not be confirmed. Check permissions and apply your selection in Manage projects."
        } else {
            state = .configured
            guidance = "The bundled helper and project list match. If a build is missing, check the IDE and terminal use this Gradle home and the same project root."
        }
    }
}
