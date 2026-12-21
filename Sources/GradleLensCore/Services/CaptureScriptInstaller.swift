import Foundation
import CryptoKit

public struct CaptureInstallStatus: Sendable, Equatable {
    public let path: String
    public let installed: Bool
    public let matchesBundled: Bool
    public let legacy: Bool

    public init(path: String, installed: Bool, matchesBundled: Bool, legacy: Bool = false) {
        self.path = path
        self.installed = installed
        self.matchesBundled = matchesBundled
        self.legacy = legacy
    }
}

public struct CaptureScriptInstaller: Sendable {
    public static let fileName = "gradlelens.init.gradle.kts"

    // Keep released digests here so an upgrade can distinguish an old build from local edits.
    private static let releasedDigests: Set<String> = [
        "903e70216d6fa10d492c6d369eb9883f6226f2f6cf03a643685646f1971980b2",
        "4c88f7660008085e04722883401015151a1688fc4d9c8073d5df3b4caad9d2b2",
        "825c78487d02ba8c28016ca188b7743784f3124aa825e185883852f4c9062d63",
        "a6b98abdc887ba752be7bd41a26aa99132a01aee2dd9bd3c0f0093ef436a8cac",
    ]

    private let homeDirectory: URL
    private let environment: [String: String]

    public init(
        homeDirectory: URL = URL(fileURLWithPath: NSHomeDirectory()),
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.homeDirectory = homeDirectory
        self.environment = environment
    }

    public func installURL(
        environment: [String: String]? = nil
    ) -> URL {
        AppPaths.gradleUserHome(
            environment: environment ?? self.environment,
            homeDirectory: homeDirectory
        )
            .appendingPathComponent("init.d", isDirectory: true)
            .appendingPathComponent(Self.fileName)
    }

    public func status(
        environment: [String: String]? = nil
    ) -> CaptureInstallStatus {
        let url = installURL(environment: environment)
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let installed = attributes != nil
        var legacy = false
        var matches = false
        if attributes?[.type] as? FileAttributeType == .typeRegular,
           let size = attributes?[.size] as? NSNumber, size.intValue <= 1_048_576,
           let onDisk = try? Data(contentsOf: url), !onDisk.isEmpty {
            matches = onDisk == Data(Self.bundledScript().utf8)
            let digest = SHA256.hash(data: onDisk).map { String(format: "%02x", $0) }.joined()
            legacy = !matches && Self.releasedDigests.contains(digest)
        }
        return CaptureInstallStatus(path: url.path, installed: installed, matchesBundled: matches, legacy: legacy)
    }

    public var scopeURL: URL {
        installURL().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("gradlelens/projects-v1.txt")
    }

    public func includesProject(_ path: String) -> Bool {
        guard let resolved = realpath(path, nil) else { return false }
        defer { free(resolved) }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: scopeURL.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let contents = try? String(contentsOf: scopeURL, encoding: .utf8) else { return false }
        let lines = contents.split(separator: "\n", omittingEmptySubsequences: false)
        return lines.first == "# GradleLens included projects v1" && lines.dropFirst().contains(Substring(String(cString: resolved)))
    }

    public func syncIncludedProjects(_ paths: [String]) throws {
        let marker = "# GradleLens included projects v1\n"
        // Match Java File.canonicalPath, including the /private prefix stripped by Foundation.
        let roots = Set(paths.map { path in
            guard let resolved = realpath(path, nil) else { return path }
            defer { free(resolved) }
            return String(cString: resolved)
        })
        guard roots.allSatisfy({ $0.rangeOfCharacter(from: .newlines) == nil }) else {
            throw GradleLensError.io("Automatic capture requires project paths without line breaks.")
        }
        let data = Data((marker + roots.sorted().map { $0 + "\n" }.joined()).utf8)
        let file = scopeURL
        let fm = FileManager.default
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let attributes = try? fm.attributesOfItem(atPath: file.path) {
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  let old = try? Data(contentsOf: file), old.starts(with: marker.utf8) else {
                throw GradleLensError.io("Unrecognized project list at \(file.path). Review it before enabling capture.")
            }
            if data != old { try data.write(to: file, options: .atomic) }
        } else {
            try data.write(to: file, options: .withoutOverwriting)
        }
    }

    public func install(
        environment: [String: String]? = nil
    ) throws {
        let url = installURL(environment: environment)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let text = Self.bundledScript()
        guard Self.looksLikeCaptureScript(text) else { throw GradleLensError.io("Capture resource missing. Reinstall GradleLens.") }
        if status(environment: environment).matchesBundled { return }
        try Data(text.utf8).write(to: url, options: .withoutOverwriting)
    }

    public func reinstall(environment: [String: String]? = nil) throws {
        let text = Self.bundledScript()
        guard Self.looksLikeCaptureScript(text) else {
            throw GradleLensError.io("Capture resource missing. Reinstall GradleLens.")
        }
        let current = status(environment: environment)
        guard current.matchesBundled || current.legacy else {
            throw GradleLensError.io("Cannot replace an unrecognized helper. Check its contents in Finder.")
        }
        try Data(text.utf8).write(to: installURL(environment: environment), options: .atomic)
    }

    public func uninstall(
        environment: [String: String]? = nil
    ) throws {
        let url = installURL(environment: environment)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let current = status(environment: environment)
        guard current.matchesBundled || current.legacy else {
            throw GradleLensError.io("The helper differs from the bundled copy. Review it in Finder.")
        }
        _ = try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }

    public static func bundledScript() -> String {
        // Never use Bundle.module. SwiftPM's generated accessor looks for
        // `<app>.app/GradleLens_GradleLensCore.bundle` and fatalErrors if that
        // path is missing — which is what a Contents/Resources layout does.
        if let text = script(fromCandidates: candidateScriptURLs()) {
            return text
        }
        return ""
    }

    static func script(fromCandidates urls: [URL]) -> String? {
        for url in urls {
            if let text = try? String(contentsOf: url, encoding: .utf8), looksLikeCaptureScript(text) {
                return text
            }
        }
        return nil
    }

    static func candidateScriptURLs(main: Bundle = .main, sourceFilePath: String = #filePath) -> [URL] {
        let fileName = Self.fileName
        let bundleDir = "GradleLens_GradleLensCore.bundle"
        var urls: [URL] = []

        if let resource = main.url(forResource: "gradlelens.init", withExtension: "gradle.kts") {
            urls.append(resource)
        }
        if let resourceURL = main.resourceURL {
            urls.append(resourceURL.appendingPathComponent(fileName))
            urls.append(resourceURL.appendingPathComponent(bundleDir).appendingPathComponent(fileName))
        }
        urls.append(main.bundleURL.appendingPathComponent(bundleDir).appendingPathComponent(fileName))
        urls.append(
            main.bundleURL
                .appendingPathComponent("Contents/Resources/\(fileName)")
        )
        urls.append(
            main.bundleURL
                .appendingPathComponent("Contents/Resources/\(bundleDir)/\(fileName)")
        )
        if main.bundleURL.pathExtension == "app" { return urls }
        if let executableDirectory = main.executableURL?.deletingLastPathComponent() {
            urls.append(executableDirectory.appendingPathComponent(bundleDir).appendingPathComponent(fileName))
            urls.append(executableDirectory.appendingPathComponent(fileName))
        }

        urls.append(
            URL(fileURLWithPath: sourceFilePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Resources", isDirectory: true)
                .appendingPathComponent(fileName)
        )
        return urls
    }

    static func looksLikeCaptureScript(_ text: String) -> Bool {
        text.contains("GradleLensCollector") && text.contains(".gradle/gradlelens/runs") && text.contains("GradleLensFinish")
    }

    public static var launcherURL: URL? {
        for script in candidateScriptURLs() {
            let launcher = script.deletingLastPathComponent().appendingPathComponent("gradlelens-run.zsh")
            if FileManager.default.fileExists(atPath: launcher.path), scriptExists(script) { return launcher }
        }
        return nil
    }

    private static func scriptExists(_ url: URL) -> Bool {
        script(fromCandidates: [url]) != nil
    }
}
