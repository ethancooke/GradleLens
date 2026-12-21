import CryptoKit
import Darwin
import Foundation

public enum SupportedIDE: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    case androidStudio = "Android Studio"
    case intellijIDEA = "IntelliJ IDEA"
    case xcode = "Xcode"
    case vsCode = "VS Code"
    case systemDefault = "Default editor"

    public var id: String { rawValue }

    fileprivate var candidateBundleNames: [String] {
        switch self {
        case .androidStudio:
            ["Android Studio.app"]
        case .intellijIDEA:
            ["IntelliJ IDEA.app", "IntelliJ IDEA CE.app", "IntelliJ IDEA Ultimate.app"]
        case .xcode:
            ["Xcode.app"]
        case .vsCode:
            ["Visual Studio Code.app"]
        case .systemDefault:
            []
        }
    }
}

public enum SourceVerificationFailure: Hashable, Sendable {
    case invalidRelativePath
    case outOfProject
    case symlinkRefused
    case notRegularFile
    case missingOrRenamed
    case contentChanged
    case lineOutOfRange(actualLineCount: Int)
    case unreadable

    public var explanation: String {
        switch self {
        case .invalidRelativePath:
            "The recorded path is not a safe project-relative path."
        case .outOfProject:
            "The resolved file path lies outside the project root."
        case .symlinkRefused:
            "Refused to open a symlinked file or directory."
        case .notRegularFile:
            "The target path is not a regular file."
        case .missingOrRenamed:
            "File not found at the recorded path; it may have been moved or renamed."
        case .contentChanged:
            "File contents changed since this build was captured, so the recorded line may no longer match."
        case .lineOutOfRange(let actualLineCount):
            actualLineCount == 1
                ? "The recorded line exceeds the file's current length (1 line)."
                : "The recorded line exceeds the file's current length (\(actualLineCount) lines)."
        case .unreadable:
            "File could not be read or exceeds the 4 MiB verification limit."
        }
    }
}

public struct VerifiedSourceTarget: Hashable, Sendable {
    public let location: SourceLocation
    public let resolvedURL: URL
    public let verifiedLine: Int?
    public let verifiedColumn: Int?
    public let totalLines: Int
    public let fingerprintVerified: Bool

    public init(
        location: SourceLocation,
        resolvedURL: URL,
        verifiedLine: Int?,
        verifiedColumn: Int?,
        totalLines: Int,
        fingerprintVerified: Bool
    ) {
        self.location = location
        self.resolvedURL = resolvedURL
        self.verifiedLine = verifiedLine
        self.verifiedColumn = verifiedColumn
        self.totalLines = totalLines
        self.fingerprintVerified = fingerprintVerified
    }
}

public enum SourceVerificationResult: Hashable, Sendable {
    case verified(VerifiedSourceTarget)
    case fallback(locationText: String, reason: SourceVerificationFailure)
}

public struct IDEOpenInvocation: Hashable, Sendable {
    public let ide: SupportedIDE
    public let executablePath: String
    public let arguments: [String]
    public let fileURL: URL

    public init(ide: SupportedIDE, executablePath: String, arguments: [String], fileURL: URL) {
        self.ide = ide
        self.executablePath = executablePath
        self.arguments = arguments
        self.fileURL = fileURL
    }
}

public struct SourceNavigator: Sendable {
    public static let maxByteCount = 4 * 1024 * 1024
    private static let openExecutablePath = "/usr/bin/open"
    private static let xedExecutablePath = "/usr/bin/xed"

    public init() {}

    public func verify(_ location: SourceLocation, in projectRoot: URL) -> SourceVerificationResult {
        let locationText = location.displayText

        guard SourceLocation.isSafeRelativePath(location.relativePath) else {
            return .fallback(locationText: locationText, reason: .invalidRelativePath)
        }

        guard projectRoot.isFileURL,
              let canonicalRoot = Self.canonicalizePath(projectRoot.path) else {
            let err = errno
            let reason: SourceVerificationFailure = (err == EACCES || err == EPERM) ? .unreadable : .missingOrRenamed
            return .fallback(locationText: locationText, reason: reason)
        }

        var rootStat = stat()
        guard stat(canonicalRoot, &rootStat) == 0 else {
            let err = errno
            let reason: SourceVerificationFailure = (err == EACCES || err == EPERM) ? .unreadable : .missingOrRenamed
            return .fallback(locationText: locationText, reason: reason)
        }
        guard (rootStat.st_mode & S_IFMT) == S_IFDIR else {
            return .fallback(locationText: locationText, reason: .notRegularFile)
        }

        let rootPrefix = canonicalRoot == "/" ? "/" : canonicalRoot + "/"
        let segments = location.relativePath.split(separator: "/").map(String.init)
        var walkedPath = canonicalRoot

        for (index, segment) in segments.enumerated() {
            walkedPath = walkedPath == "/" ? "/\(segment)" : "\(walkedPath)/\(segment)"
            var entryStat = stat()
            if lstat(walkedPath, &entryStat) != 0 {
                let err = errno
                if err == ENOENT || err == ENOTDIR {
                    return .fallback(locationText: locationText, reason: .missingOrRenamed)
                }
                return .fallback(locationText: locationText, reason: .unreadable)
            }
            let fileType = entryStat.st_mode & S_IFMT
            if fileType == S_IFLNK {
                return .fallback(locationText: locationText, reason: .symlinkRefused)
            }
            let isLast = index == segments.count - 1
            if !isLast && fileType != S_IFDIR {
                return .fallback(locationText: locationText, reason: .missingOrRenamed)
            }
            if isLast && fileType != S_IFREG {
                return .fallback(locationText: locationText, reason: .notRegularFile)
            }
        }

        guard let canonicalFile = Self.canonicalizePath(walkedPath) else {
            let err = errno
            if err == ENOENT || err == ENOTDIR {
                return .fallback(locationText: locationText, reason: .missingOrRenamed)
            }
            return .fallback(locationText: locationText, reason: .unreadable)
        }
        guard canonicalFile.hasPrefix(rootPrefix), canonicalFile == walkedPath else {
            return .fallback(locationText: locationText, reason: .outOfProject)
        }

        // O_NOFOLLOW closes the race window if a symlink is swapped in after lstat.
        let fd = Darwin.open(canonicalFile, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else {
            let err = errno
            switch err {
            case ENOENT, ENOTDIR:
                return .fallback(locationText: locationText, reason: .missingOrRenamed)
            case ELOOP:
                return .fallback(locationText: locationText, reason: .symlinkRefused)
            default:
                return .fallback(locationText: locationText, reason: .unreadable)
            }
        }
        defer { Darwin.close(fd) }

        var fileStat = stat()
        guard fstat(fd, &fileStat) == 0 else {
            return .fallback(locationText: locationText, reason: .unreadable)
        }
        guard (fileStat.st_mode & S_IFMT) == S_IFREG else {
            return .fallback(locationText: locationText, reason: .notRegularFile)
        }
        guard fileStat.st_size >= 0 && fileStat.st_size <= Self.maxByteCount else {
            return .fallback(locationText: locationText, reason: .unreadable)
        }

        let shouldHash = location.contentSHA256 != nil
        var hasher = SHA256()
        var totalBytes = 0
        var newlineCount = 0
        var lastByte: UInt8 = 0
        var buffer = [UInt8](repeating: 0, count: 65_536)

        while true {
            let bytesRead = buffer.withUnsafeMutableBytes { raw in
                Darwin.read(fd, raw.baseAddress, raw.count)
            }
            if bytesRead > 0 {
                totalBytes += bytesRead
                if totalBytes > Self.maxByteCount {
                    return .fallback(locationText: locationText, reason: .unreadable)
                }
                if shouldHash {
                    buffer.withUnsafeBytes { raw in
                        hasher.update(bufferPointer: UnsafeRawBufferPointer(start: raw.baseAddress, count: bytesRead))
                    }
                }
                for index in 0..<bytesRead where buffer[index] == 0x0A {
                    newlineCount += 1
                }
                lastByte = buffer[bytesRead - 1]
            } else if bytesRead == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                return .fallback(locationText: locationText, reason: .unreadable)
            }
        }

        let fingerprintVerified: Bool
        if let expectedSHA256 = location.contentSHA256 {
            let actualSHA256 = Data(hasher.finalize()).base64EncodedString()
            guard actualSHA256 == expectedSHA256 else {
                return .fallback(locationText: locationText, reason: .contentChanged)
            }
            fingerprintVerified = true
        } else {
            fingerprintVerified = false
        }

        let totalLines = totalBytes == 0 ? 0 : (lastByte == 0x0A ? newlineCount : newlineCount + 1)
        if let line = location.line, line > totalLines {
            return .fallback(
                locationText: locationText,
                reason: .lineOutOfRange(actualLineCount: totalLines)
            )
        }

        let resolvedURL = URL(fileURLWithPath: canonicalFile, isDirectory: false)
        return .verified(
            VerifiedSourceTarget(
                location: location,
                resolvedURL: resolvedURL,
                verifiedLine: location.line,
                verifiedColumn: location.column,
                totalLines: totalLines,
                fingerprintVerified: fingerprintVerified
            )
        )
    }

    public func verify(
        rawPath: String,
        line: Int? = nil,
        column: Int? = nil,
        contentSHA256: String? = nil,
        in projectRoot: URL
    ) -> SourceVerificationResult {
        let fallbackText = Self.formatLocationText(path: rawPath, line: line, column: column)

        guard SourceLocation.isSafeRelativePath(rawPath) else {
            let reason = Self.classifyUnsafeRawPath(rawPath, in: projectRoot)
            return .fallback(locationText: fallbackText, reason: reason)
        }

        guard let location = SourceLocation(
            relativePath: rawPath,
            line: line,
            column: column,
            contentSHA256: contentSHA256
        ) else {
            return .fallback(locationText: fallbackText, reason: .invalidRelativePath)
        }

        return verify(location, in: projectRoot)
    }

    public func invocation(
        for target: VerifiedSourceTarget,
        preferredIDE: SupportedIDE,
        installedApps: [SupportedIDE: URL]? = nil
    ) -> IDEOpenInvocation {
        let fileURL = target.resolvedURL
        let filePath = fileURL.path

        let availableApps = installedApps ?? Self.detectInstalledApps()

        guard preferredIDE != .systemDefault, let appURL = availableApps[preferredIDE] else {
            return IDEOpenInvocation(
                ide: .systemDefault,
                executablePath: Self.openExecutablePath,
                arguments: [filePath],
                fileURL: fileURL
            )
        }

        switch preferredIDE {
        case .androidStudio, .intellijIDEA:
            var args = ["-a", appURL.path]
            if let line = target.verifiedLine {
                args.append(contentsOf: ["--args", "--line", String(line)])
                if let column = target.verifiedColumn {
                    args.append(contentsOf: ["--column", String(column)])
                }
                args.append(filePath)
            } else {
                args.append(filePath)
            }
            return IDEOpenInvocation(
                ide: preferredIDE,
                executablePath: Self.openExecutablePath,
                arguments: args,
                fileURL: fileURL
            )

        case .xcode:
            if FileManager.default.isExecutableFile(atPath: Self.xedExecutablePath) {
                var args: [String] = []
                if let line = target.verifiedLine {
                    args.append(contentsOf: ["--line", String(line)])
                }
                args.append(filePath)
                return IDEOpenInvocation(
                    ide: .xcode,
                    executablePath: Self.xedExecutablePath,
                    arguments: args,
                    fileURL: fileURL
                )
            }
            return IDEOpenInvocation(
                ide: .xcode,
                executablePath: Self.openExecutablePath,
                arguments: ["-a", appURL.path, filePath],
                fileURL: fileURL
            )

        case .vsCode:
            let gotoTarget = Self.formatLocationText(
                path: filePath,
                line: target.verifiedLine,
                column: target.verifiedColumn
            )
            let bundledCLI = appURL.appendingPathComponent("Contents/Resources/app/bin/code")
            if FileManager.default.isExecutableFile(atPath: bundledCLI.path) {
                let args = target.verifiedLine != nil ? ["--goto", gotoTarget] : [filePath]
                return IDEOpenInvocation(
                    ide: .vsCode,
                    executablePath: bundledCLI.path,
                    arguments: args,
                    fileURL: fileURL
                )
            }
            let args = target.verifiedLine != nil
                ? ["-a", appURL.path, "--args", "--goto", gotoTarget]
                : ["-a", appURL.path, filePath]
            return IDEOpenInvocation(
                ide: .vsCode,
                executablePath: Self.openExecutablePath,
                arguments: args,
                fileURL: fileURL
            )

        case .systemDefault:
            return IDEOpenInvocation(
                ide: .systemDefault,
                executablePath: Self.openExecutablePath,
                arguments: [filePath],
                fileURL: fileURL
            )
        }
    }

    public static func detectInstalledApps(searchDirectories: [URL]? = nil) -> [SupportedIDE: URL] {
        let directories = searchDirectories ?? [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true),
        ]
        let fileManager = FileManager.default
        var found: [SupportedIDE: URL] = [:]

        for ide in SupportedIDE.allCases where ide != .systemDefault {
            outer: for directory in directories {
                for bundleName in ide.candidateBundleNames {
                    let candidate = directory.appendingPathComponent(bundleName, isDirectory: true)
                    var isDirectory: ObjCBool = false
                    if fileManager.fileExists(atPath: candidate.path, isDirectory: &isDirectory),
                       isDirectory.boolValue {
                        found[ide] = candidate
                        break outer
                    }
                }
            }
        }
        return found
    }

    private static func canonicalizePath(_ path: String) -> String? {
        guard !path.isEmpty, !path.contains("\0") else { return nil }
        guard let resolved = Darwin.realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private static func classifyUnsafeRawPath(_ rawPath: String, in projectRoot: URL) -> SourceVerificationFailure {
        let hasControlChars = rawPath.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
        guard !rawPath.isEmpty,
              rawPath.count <= 256,
              !rawPath.contains("\\"),
              !rawPath.hasPrefix("~"),
              !hasControlChars else {
            return .invalidRelativePath
        }

        let rootPath = canonicalizePath(projectRoot.path) ?? projectRoot.standardizedFileURL.path
        let rootPrefix = rootPath == "/" ? "/" : rootPath + "/"

        if rawPath.hasPrefix("/") {
            let resolved = canonicalizePath(rawPath) ?? URL(fileURLWithPath: rawPath).standardizedFileURL.path
            return resolved.hasPrefix(rootPrefix) ? .invalidRelativePath : .outOfProject
        }

        let segments = rawPath.split(separator: "/", omittingEmptySubsequences: false)
        if segments.contains("..") {
            let combined = URL(fileURLWithPath: rootPath, isDirectory: true)
                .appendingPathComponent(rawPath)
                .standardizedFileURL
                .path
            return combined.hasPrefix(rootPrefix) ? .invalidRelativePath : .outOfProject
        }

        return .invalidRelativePath
    }

    private static func formatLocationText(path: String, line: Int?, column: Int?) -> String {
        switch (line, column) {
        case let (line?, column?): "\(path):\(line):\(column)"
        case let (line?, nil): "\(path):\(line)"
        default: path
        }
    }
}
