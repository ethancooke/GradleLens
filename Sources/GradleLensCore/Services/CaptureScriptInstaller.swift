import CryptoKit
import Foundation

public struct CaptureInstallStatus: Sendable, Equatable {
    public let path: String
    public let jarPath: String
    public let installed: Bool
    public let matchesBundled: Bool
    public let legacy: Bool
    public let interrupted: Bool
    public let conflict: String?

    public init(
        path: String,
        installed: Bool,
        matchesBundled: Bool,
        legacy: Bool = false,
        jarPath: String = "",
        interrupted: Bool = false,
        conflict: String? = nil
    ) {
        self.path = path
        self.jarPath = jarPath
        self.installed = installed
        self.matchesBundled = matchesBundled
        self.legacy = legacy
        self.interrupted = interrupted
        self.conflict = conflict
    }
}

public struct CaptureScriptInstaller: Sendable {
    public static let fileName = "gradlelens.init.gradle"
    public static let collectorJarFileName = "gradlelens-collector.jar"
    public static let legacyFileName = "gradlelens.init.gradle.kts"

    // Keep released digests here so upgrades distinguish older releases from local edits.
    static let releasedLegacyScriptDigests: Set<String> = [
        "903e70216d6fa10d492c6d369eb9883f6226f2f6cf03a643685646f1971980b2",
        "4c88f7660008085e04722883401015151a1688fc4d9c8073d5df3b4caad9d2b2",
        "825c78487d02ba8c28016ca188b7743784f3124aa825e185883852f4c9062d63",
        "a6b98abdc887ba752be7bd41a26aa99132a01aee2dd9bd3c0f0093ef436a8cac",
        "a74784e9b1536732228fec4c6a5844e327418072a829767a3abd1c22980d2b09",
        "c2b74edd8caf6bf02511218d029765d33c268f47f24fd620d3d28d92ae17e6a5",
    ]
    static let releasedBootstrapDigests: Set<String> = [
        "f0ed0a11fee9c0a291bc771b3066f5d3e7c7738ab1791a9a3689b40d71350930",
        "ff08255bbc91e69eafeb174b9521c472b02f1436416ffae0f01855bcc2e7a654",
    ]
    static let releasedJarDigests: Set<String> = [
        "eaeec7aaab4dabb636fc2225bf94e52d98248be4fa8c35fd035001ba84326961",
        "41222ddf2e53e8703eafdf4f3a49e6f648d8abb98bd7b7b43b936c8d778dc0da",
        "b7c7f24d0df8141022cba5f262665b11ca004b6413f3ffe64c865c6ed249def5",
        "e2c457ef580b725080ac8488499ce9e2181e4c9137b8e0880534db1f49f2a4c1",
        "1ccc253184c41e8e167d61573017e0acc07d5788528476a1a6f3408b0cce2a07",
    ]

    enum FaultPoint: Sendable {
        case afterStageJar
        case afterSwapJar
        case afterSwapBootstrap
    }

    private enum ArtifactState {
        case absent
        case matchesBundled
        case recognizedOlder
        case conflict(String)

        var exists: Bool {
            if case .absent = self { return false }
            return true
        }

        var isConflict: Bool {
            if case .conflict = self { return true }
            return false
        }
    }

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
        gradleHomeURL(environment: environment)
            .appendingPathComponent("init.d", isDirectory: true)
            .appendingPathComponent(Self.fileName)
    }

    public func collectorJarURL(
        environment: [String: String]? = nil
    ) -> URL {
        gradleHomeURL(environment: environment)
            .appendingPathComponent("gradlelens", isDirectory: true)
            .appendingPathComponent(Self.collectorJarFileName)
    }

    public func legacyInstallURL(
        environment: [String: String]? = nil
    ) -> URL {
        gradleHomeURL(environment: environment)
            .appendingPathComponent("init.d", isDirectory: true)
            .appendingPathComponent(Self.legacyFileName)
    }

    private func gradleHomeURL(environment: [String: String]? = nil) -> URL {
        AppPaths.gradleUserHome(
            environment: environment ?? self.environment,
            homeDirectory: homeDirectory
        )
    }

    public func status(
        environment: [String: String]? = nil
    ) -> CaptureInstallStatus {
        let bootstrapURL = installURL(environment: environment)
        let jarURL = collectorJarURL(environment: environment)
        let legacyURL = legacyInstallURL(environment: environment)
        let bundledBootstrap = Data(Self.bundledScript().utf8)
        let bundledJar = Self.bundledCollectorJar()

        let bootstrapState = inspectArtifact(
            at: bootstrapURL,
            label: Self.fileName,
            bundled: bundledBootstrap,
            recognizedOlder: Self.releasedBootstrapDigests
        )
        let jarState = inspectArtifact(
            at: jarURL,
            label: Self.collectorJarFileName,
            bundled: bundledJar,
            recognizedOlder: Self.releasedJarDigests
        )
        let legacyState = inspectArtifact(
            at: legacyURL,
            label: Self.legacyFileName,
            bundled: nil,
            recognizedOlder: Self.releasedLegacyScriptDigests
        )
        let hasStagingResidue = hasLeftoverStaging(bootstrapURL: bootstrapURL, jarURL: jarURL)

        let conflicts = [bootstrapState, jarState, legacyState].compactMap { state -> String? in
            if case let .conflict(reason) = state { return reason }
            return nil
        }

        let installed = bootstrapState.exists || jarState.exists || legacyState.exists || hasStagingResidue

        if !conflicts.isEmpty {
            let activePath = legacyState.isConflict && !bootstrapState.exists ? legacyURL.path : bootstrapURL.path
            return CaptureInstallStatus(
                path: activePath,
                installed: true,
                matchesBundled: false,
                legacy: false,
                jarPath: jarURL.path,
                interrupted: hasStagingResidue,
                conflict: conflicts.joined(separator: " ")
            )
        }

        if case .matchesBundled = bootstrapState,
           case .matchesBundled = jarState,
           !legacyState.exists,
           !hasStagingResidue {
            return CaptureInstallStatus(
                path: bootstrapURL.path,
                installed: true,
                matchesBundled: true,
                legacy: false,
                jarPath: jarURL.path,
                interrupted: false,
                conflict: nil
            )
        }

        let isLegacy = (legacyState.exists && !legacyState.isConflict)
            || isRecognizedOlder(bootstrapState)
            || isRecognizedOlder(jarState)

        let halfInstalled = (bootstrapState.exists != jarState.exists)
        let interrupted = hasStagingResidue || (halfInstalled && !legacyState.exists)

        let activePath = (!bootstrapState.exists && legacyState.exists) ? legacyURL.path : bootstrapURL.path
        let note: String?
        if interrupted {
            note = "A previous helper install or update did not finish cleanly. Repair or reinstall it in Settings."
        } else {
            note = nil
        }

        return CaptureInstallStatus(
            path: activePath,
            installed: installed,
            matchesBundled: false,
            legacy: isLegacy && !interrupted,
            jarPath: jarURL.path,
            interrupted: interrupted,
            conflict: note
        )
    }

    public var scopeURL: URL {
        gradleHomeURL().appendingPathComponent("gradlelens/projects-v1.txt")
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
        try performInstall(environment: environment, fault: nil)
    }

    func performInstall(
        environment: [String: String]? = nil,
        fault: FaultPoint?
    ) throws {
        let (bootstrapData, jarData) = try validatedBundle()
        let current = status(environment: environment)
        if current.matchesBundled { return }
        if let conflict = current.conflict {
            throw GradleLensError.io(conflict)
        }
        if current.installed {
            throw GradleLensError.io(
                "An existing GradleLens helper is already present at \(current.path). Use Update or Reinstall in Settings."
            )
        }
        try transactionalInstall(
            bootstrapData: bootstrapData,
            jarData: jarData,
            environment: environment,
            fault: fault
        )
    }

    public func reinstall(environment: [String: String]? = nil) throws {
        try performReinstall(environment: environment, fault: nil)
    }

    func performReinstall(
        environment: [String: String]? = nil,
        fault: FaultPoint?
    ) throws {
        let (bootstrapData, jarData) = try validatedBundle()
        let current = status(environment: environment)
        guard current.matchesBundled || current.legacy || current.interrupted else {
            throw GradleLensError.io(
                current.conflict ?? "Cannot replace an unrecognized helper. Check its contents in Finder."
            )
        }
        try transactionalInstall(
            bootstrapData: bootstrapData,
            jarData: jarData,
            environment: environment,
            fault: fault
        )
    }

    public func uninstall(
        environment: [String: String]? = nil
    ) throws {
        let current = status(environment: environment)
        guard current.installed else { return }
        guard current.matchesBundled || current.legacy || current.interrupted else {
            throw GradleLensError.io(
                current.conflict ?? "The helper differs from the bundled copy. Review it in Finder."
            )
        }
        let fm = FileManager.default
        let bootstrapURL = installURL(environment: environment)
        let jarURL = collectorJarURL(environment: environment)
        let legacyURL = legacyInstallURL(environment: environment)
        for url in [bootstrapURL, jarURL, legacyURL] {
            if fm.fileExists(atPath: url.path) {
                _ = try fm.trashItem(at: url, resultingItemURL: nil)
            }
        }
        cleanupStaging(bootstrapURL: bootstrapURL, jarURL: jarURL)
    }

    private func validatedBundle() throws -> (Data, Data) {
        let text = Self.bundledScript()
        guard Self.looksLikeCaptureScript(text) else {
            throw GradleLensError.io("Capture bootstrap resource missing. Reinstall GradleLens.")
        }
        let jar = Self.bundledCollectorJar()
        guard Self.looksLikeCollectorJar(jar) else {
            throw GradleLensError.io("Capture collector JAR resource missing. Reinstall GradleLens.")
        }
        return (Data(text.utf8), jar)
    }

    private func transactionalInstall(
        bootstrapData: Data,
        jarData: Data,
        environment: [String: String]?,
        fault: FaultPoint?
    ) throws {
        let fm = FileManager.default
        let bootstrapURL = installURL(environment: environment)
        let jarURL = collectorJarURL(environment: environment)
        let legacyURL = legacyInstallURL(environment: environment)
        try fm.createDirectory(at: bootstrapURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: jarURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        let jarStage = jarURL.appendingPathExtension("tmp")
        let bootstrapStage = bootstrapURL.appendingPathExtension("tmp")
        let jarBackup = jarURL.appendingPathExtension("bak")
        let bootstrapBackup = bootstrapURL.appendingPathExtension("bak")
        let legacyBackup = legacyURL.appendingPathExtension("bak")

        // Back up any recognized files before mutating so an interrupted update rolls back cleanly.
        let hadJar = fm.fileExists(atPath: jarURL.path)
        let hadBootstrap = fm.fileExists(atPath: bootstrapURL.path)
        let hadLegacy = fm.fileExists(atPath: legacyURL.path)

        try? fm.removeItem(at: jarStage)
        try? fm.removeItem(at: bootstrapStage)
        try? fm.removeItem(at: jarBackup)
        try? fm.removeItem(at: bootstrapBackup)
        try? fm.removeItem(at: legacyBackup)

        var swappedJar = false
        var swappedBootstrap = false
        var removedLegacy = false

        do {
            if hadJar { try fm.copyItem(at: jarURL, to: jarBackup) }
            if hadBootstrap { try fm.copyItem(at: bootstrapURL, to: bootstrapBackup) }
            if hadLegacy { try fm.copyItem(at: legacyURL, to: legacyBackup) }

            try jarData.write(to: jarStage, options: .atomic)
            if fault == .afterStageJar {
                throw GradleLensError.io("Simulated interruption after staging collector JAR.")
            }
            try bootstrapData.write(to: bootstrapStage, options: .atomic)

            try replaceFile(at: jarURL, with: jarStage)
            swappedJar = true
            if fault == .afterSwapJar {
                throw GradleLensError.io("Simulated interruption after replacing collector JAR.")
            }

            try replaceFile(at: bootstrapURL, with: bootstrapStage)
            swappedBootstrap = true
            if fault == .afterSwapBootstrap {
                throw GradleLensError.io("Simulated interruption after replacing bootstrap script.")
            }

            if hadLegacy {
                try fm.removeItem(at: legacyURL)
                removedLegacy = true
            }

            try? fm.removeItem(at: jarBackup)
            try? fm.removeItem(at: bootstrapBackup)
            try? fm.removeItem(at: legacyBackup)
            cleanupStaging(bootstrapURL: bootstrapURL, jarURL: jarURL)
        } catch {
            // Roll back all mutated artifacts to their pre-update state.
            if removedLegacy && fm.fileExists(atPath: legacyBackup.path) {
                try? replaceFile(at: legacyURL, with: legacyBackup)
            }
            if swappedBootstrap {
                if hadBootstrap && fm.fileExists(atPath: bootstrapBackup.path) {
                    try? replaceFile(at: bootstrapURL, with: bootstrapBackup)
                } else {
                    try? fm.removeItem(at: bootstrapURL)
                }
            }
            if swappedJar {
                if hadJar && fm.fileExists(atPath: jarBackup.path) {
                    try? replaceFile(at: jarURL, with: jarBackup)
                } else {
                    try? fm.removeItem(at: jarURL)
                }
            }
            try? fm.removeItem(at: jarStage)
            try? fm.removeItem(at: bootstrapStage)
            try? fm.removeItem(at: jarBackup)
            try? fm.removeItem(at: bootstrapBackup)
            try? fm.removeItem(at: legacyBackup)
            throw error
        }
    }

    private func replaceFile(at destination: URL, with staged: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            _ = try fm.replaceItemAt(destination, withItemAt: staged)
        } else {
            try fm.moveItem(at: staged, to: destination)
        }
    }

    private func inspectArtifact(
        at url: URL,
        label: String,
        bundled: Data?,
        recognizedOlder: Set<String>
    ) -> ArtifactState {
        let fm = FileManager.default
        guard let attributes = try? fm.attributesOfItem(atPath: url.path) else {
            return .absent
        }
        guard attributes[.type] as? FileAttributeType == .typeRegular else {
            return .conflict("\(label) at \(url.path) is a symlink or directory. Review it in Finder before changing capture.")
        }
        guard let size = attributes[.size] as? NSNumber, size.intValue > 0, size.intValue <= 2_097_152,
              let onDisk = try? Data(contentsOf: url), !onDisk.isEmpty else {
            return .conflict("\(label) at \(url.path) could not be read or exceeds size bounds. Review it in Finder.")
        }
        if let bundled, !bundled.isEmpty, onDisk == bundled {
            return .matchesBundled
        }
        let digest = SHA256.hash(data: onDisk).map { String(format: "%02x", $0) }.joined()
        if recognizedOlder.contains(digest) {
            return .recognizedOlder
        }
        return .conflict("\(label) at \(url.path) differs from GradleLens's bundled copy. Review it in Finder before replacing.")
    }

    private func isRecognizedOlder(_ state: ArtifactState) -> Bool {
        if case .recognizedOlder = state { return true }
        return false
    }

    private func hasLeftoverStaging(bootstrapURL: URL, jarURL: URL) -> Bool {
        let fm = FileManager.default
        let candidates = [
            bootstrapURL.appendingPathExtension("tmp"),
            bootstrapURL.appendingPathExtension("bak"),
            jarURL.appendingPathExtension("tmp"),
            jarURL.appendingPathExtension("bak"),
        ]
        return candidates.contains { fm.fileExists(atPath: $0.path) }
    }

    private func cleanupStaging(bootstrapURL: URL, jarURL: URL) {
        let fm = FileManager.default
        for ext in ["tmp", "bak"] {
            try? fm.removeItem(at: bootstrapURL.appendingPathExtension(ext))
            try? fm.removeItem(at: jarURL.appendingPathExtension(ext))
        }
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

    public static func bundledCollectorJar() -> Data {
        for scriptURL in candidateScriptURLs() {
            let jarURL = scriptURL.deletingLastPathComponent().appendingPathComponent(Self.collectorJarFileName)
            if let data = try? Data(contentsOf: jarURL), looksLikeCollectorJar(data) {
                return data
            }
        }
        return Data()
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

        if let resource = main.url(forResource: "gradlelens.init", withExtension: "gradle") {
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
        text.contains("com.gradlelens.collector.GradleLensPlugin")
            && text.contains("gradlelens-collector.jar")
    }

    static func looksLikeCollectorJar(_ data: Data) -> Bool {
        // ZIP/JAR magic bytes "PK\x03\x04" and reasonable size
        data.count >= 1024 && data.count <= 2_097_152
            && data[0] == 0x50 && data[1] == 0x4B && data[2] == 0x03 && data[3] == 0x04
    }

    public static var launcherURL: URL? {
        for script in candidateScriptURLs() {
            let dir = script.deletingLastPathComponent()
            let launcher = dir.appendingPathComponent("gradlelens-run.zsh")
            let jar = dir.appendingPathComponent(Self.collectorJarFileName)
            if FileManager.default.fileExists(atPath: launcher.path),
               FileManager.default.fileExists(atPath: jar.path),
               scriptExists(script) {
                return launcher
            }
        }
        return nil
    }

    private static func scriptExists(_ url: URL) -> Bool {
        script(fromCandidates: [url]) != nil
    }
}
