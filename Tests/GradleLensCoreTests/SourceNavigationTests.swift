import CryptoKit
import Darwin
import Foundation
import Testing
@testable import GradleLensCore

@Suite("Source navigation")
struct SourceNavigationTests {
    private let navigator = SourceNavigator()

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gradlelens-source-nav-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeFile(_ content: String, to relativePath: String, in root: URL) throws -> (url: URL, sha256: String) {
        let url = root.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = Data(content.utf8)
        try data.write(to: url)
        let digest = Data(SHA256.hash(data: data)).base64EncodedString()
        return (url, digest)
    }

    private func canonical(_ url: URL) -> URL {
        guard let resolved = Darwin.realpath(url.path, nil) else { return url }
        defer { free(resolved) }
        return URL(fileURLWithPath: String(cString: resolved), isDirectory: false)
    }

    @Test("Verifies valid project-relative file and line with and without SHA-256")
    func verifiesValidFileAndLine() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let content = "package demo\n\nclass App {\n    val ready = true\n}\n"
        let (fileURL, digest) = try writeFile(content, to: "src/main/kotlin/App.kt", in: root)

        let withDigest = try #require(
            SourceLocation(relativePath: "src/main/kotlin/App.kt", line: 4, column: 9, contentSHA256: digest)
        )
        guard case .verified(let targetA) = navigator.verify(withDigest, in: root) else {
            Issue.record("Expected verified result with matching SHA-256")
            return
        }
        #expect(targetA.resolvedURL.path == canonical(fileURL).path)
        #expect(targetA.verifiedLine == 4)
        #expect(targetA.verifiedColumn == 9)
        #expect(targetA.totalLines == 5)
        #expect(targetA.fingerprintVerified)

        let withoutDigest = try #require(
            SourceLocation(relativePath: "src/main/kotlin/App.kt", line: 5)
        )
        guard case .verified(let targetB) = navigator.verify(withoutDigest, in: root) else {
            Issue.record("Expected verified result without SHA-256")
            return
        }
        #expect(targetB.resolvedURL.path == canonical(fileURL).path)
        #expect(targetB.verifiedLine == 5)
        #expect(targetB.verifiedColumn == nil)
        #expect(targetB.totalLines == 5)
        #expect(!targetB.fingerprintVerified)
    }

    @Test("Handles trailing newline and empty files accurately when counting lines")
    func lineCountingEdgeCases() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        _ = try writeFile("single line without newline", to: "One.kt", in: root)
        let oneLoc = try #require(SourceLocation(relativePath: "One.kt", line: 1))
        guard case .verified(let oneTarget) = navigator.verify(oneLoc, in: root) else {
            Issue.record("Expected One.kt line 1 to verify")
            return
        }
        #expect(oneTarget.totalLines == 1)

        _ = try writeFile("a\nb\n", to: "Two.kt", in: root)
        let twoPastEnd = try #require(SourceLocation(relativePath: "Two.kt", line: 3))
        #expect(
            navigator.verify(twoPastEnd, in: root)
                == .fallback(locationText: "Two.kt:3", reason: .lineOutOfRange(actualLineCount: 2))
        )

        _ = try writeFile("", to: "Empty.kt", in: root)
        let emptyNoLine = try #require(SourceLocation(relativePath: "Empty.kt"))
        guard case .verified(let emptyTarget) = navigator.verify(emptyNoLine, in: root) else {
            Issue.record("Expected Empty.kt without line number to verify")
            return
        }
        #expect(emptyTarget.totalLines == 0)

        let emptyLineOne = try #require(SourceLocation(relativePath: "Empty.kt", line: 1))
        #expect(
            navigator.verify(emptyLineOne, in: root)
                == .fallback(locationText: "Empty.kt:1", reason: .lineOutOfRange(actualLineCount: 0))
        )
    }

    @Test("Falls back cleanly when file has been renamed")
    func renamedFileFallback() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let (originalURL, digest) = try writeFile("class App\n", to: "src/App.kt", in: root)
        let renamedURL = root.appendingPathComponent("src/RenamedApp.kt")
        try FileManager.default.moveItem(at: originalURL, to: renamedURL)

        let location = try #require(
            SourceLocation(relativePath: "src/App.kt", line: 1, column: 7, contentSHA256: digest)
        )
        let result = navigator.verify(location, in: root)
        #expect(result == .fallback(locationText: "src/App.kt:1:7", reason: .missingOrRenamed))
        if case .fallback(_, let reason) = result {
            #expect(reason.explanation.localizedCaseInsensitiveContains("renamed"))
        }
    }

    @Test("Falls back when file content changes or shrinks past requested line")
    func changedFileFallback() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let (_, originalDigest) = try writeFile("line 1\nline 2\nline 3\nline 4\n", to: "src/Main.kt", in: root)
        _ = try writeFile("line 1\nupdated line 2\nline 3\nline 4\n", to: "src/Main.kt", in: root)

        let withDigest = try #require(
            SourceLocation(relativePath: "src/Main.kt", line: 2, contentSHA256: originalDigest)
        )
        #expect(
            navigator.verify(withDigest, in: root)
                == .fallback(locationText: "src/Main.kt:2", reason: .contentChanged)
        )

        _ = try writeFile("only one line\n", to: "src/Main.kt", in: root)
        let withoutDigest = try #require(
            SourceLocation(relativePath: "src/Main.kt", line: 4, column: 1)
        )
        #expect(
            navigator.verify(withoutDigest, in: root)
                == .fallback(locationText: "src/Main.kt:4:1", reason: .lineOutOfRange(actualLineCount: 1))
        )
    }

    @Test("Falls back when file is missing")
    func missingFileFallback() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let location = try #require(SourceLocation(relativePath: "src/Missing.kt", line: 12))
        #expect(
            navigator.verify(location, in: root)
                == .fallback(locationText: "src/Missing.kt:12", reason: .missingOrRenamed)
        )
    }

    @Test("Refuses traversal, absolute paths, symlinks, and non-regular files")
    func rejectsOutOfProjectAndSymlinks() throws {
        let parent = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: parent) }

        let root = parent.appendingPathComponent("project", isDirectory: true)
        let outside = parent.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)

        let (outsideFile, _) = try writeFile("secret\n", to: "outside.kt", in: outside)
        let (insideFile, _) = try writeFile("ok\n", to: "real/Target.kt", in: root)

        let traversal = navigator.verify(rawPath: "../outside/outside.kt", line: 3, in: root)
        #expect(traversal == .fallback(locationText: "../outside/outside.kt:3", reason: .outOfProject))

        let absoluteOutside = navigator.verify(rawPath: "/etc/hosts", line: 1, in: root)
        #expect(absoluteOutside == .fallback(locationText: "/etc/hosts:1", reason: .outOfProject))

        let absoluteInside = navigator.verify(rawPath: insideFile.path, line: 1, in: root)
        #expect(absoluteInside == .fallback(locationText: "\(insideFile.path):1", reason: .invalidRelativePath))

        let controlChar = navigator.verify(rawPath: "src/Bad\nFile.kt", line: 1, in: root)
        #expect(controlChar == .fallback(locationText: "src/Bad\nFile.kt:1", reason: .invalidRelativePath))

        let fileLink = root.appendingPathComponent("link.kt")
        try FileManager.default.createSymbolicLink(at: fileLink, withDestinationURL: outsideFile)
        let fileLinkLoc = try #require(SourceLocation(relativePath: "link.kt", line: 1))
        #expect(
            navigator.verify(fileLinkLoc, in: root)
                == .fallback(locationText: "link.kt:1", reason: .symlinkRefused)
        )

        let dirLink = root.appendingPathComponent("linked-dir")
        try FileManager.default.createSymbolicLink(at: dirLink, withDestinationURL: outside)
        let dirLinkLoc = try #require(SourceLocation(relativePath: "linked-dir/outside.kt", line: 1))
        #expect(
            navigator.verify(dirLinkLoc, in: root)
                == .fallback(locationText: "linked-dir/outside.kt:1", reason: .symlinkRefused)
        )

        let directoryLoc = try #require(SourceLocation(relativePath: "real"))
        #expect(
            navigator.verify(directoryLoc, in: root)
                == .fallback(locationText: "real", reason: .notRegularFile)
        )
    }

    @Test("Builds argv-safe IDE invocations without shell interpolation")
    func buildsSafeIDEInvocations() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let relative = "src/my file $(touch pwned); 'test'.kt"
        let (fileURL, digest) = try writeFile("line 1\nline 2\nline 3\n", to: relative, in: root)
        let location = try #require(
            SourceLocation(relativePath: relative, line: 2, column: 5, contentSHA256: digest)
        )
        guard case .verified(let target) = navigator.verify(location, in: root) else {
            Issue.record("Expected verified target for filename with shell metacharacters")
            return
        }
        let expectedPath = canonical(fileURL).path

        let installedApps: [SupportedIDE: URL] = [
            .androidStudio: URL(fileURLWithPath: "/Applications/Android Studio.app"),
            .intellijIDEA: URL(fileURLWithPath: "/Applications/IntelliJ IDEA.app"),
            .xcode: URL(fileURLWithPath: "/Applications/Xcode.app"),
            .vsCode: URL(fileURLWithPath: "/Applications/Visual Studio Code.app"),
        ]

        let android = navigator.invocation(for: target, preferredIDE: .androidStudio, installedApps: installedApps)
        #expect(android.ide == .androidStudio)
        #expect(android.executablePath == "/usr/bin/open")
        #expect(android.arguments == [
            "-a", "/Applications/Android Studio.app",
            "--args", "--line", "2", "--column", "5",
            expectedPath,
        ])

        let intellij = navigator.invocation(for: target, preferredIDE: .intellijIDEA, installedApps: installedApps)
        #expect(intellij.ide == .intellijIDEA)
        #expect(intellij.executablePath == "/usr/bin/open")
        #expect(intellij.arguments == [
            "-a", "/Applications/IntelliJ IDEA.app",
            "--args", "--line", "2", "--column", "5",
            expectedPath,
        ])

        let xcode = navigator.invocation(for: target, preferredIDE: .xcode, installedApps: installedApps)
        #expect(xcode.ide == .xcode)
        if FileManager.default.isExecutableFile(atPath: "/usr/bin/xed") {
            #expect(xcode.executablePath == "/usr/bin/xed")
            #expect(xcode.arguments == ["--line", "2", expectedPath])
        } else {
            #expect(xcode.executablePath == "/usr/bin/open")
            #expect(xcode.arguments == ["-a", "/Applications/Xcode.app", expectedPath])
        }

        let vsCode = navigator.invocation(for: target, preferredIDE: .vsCode, installedApps: installedApps)
        #expect(vsCode.ide == .vsCode)
        #expect(vsCode.arguments.contains("--goto"))
        #expect(vsCode.arguments.contains("\(expectedPath):2:5"))

        let defaultEditor = navigator.invocation(for: target, preferredIDE: .systemDefault, installedApps: installedApps)
        #expect(defaultEditor.ide == .systemDefault)
        #expect(defaultEditor.executablePath == "/usr/bin/open")
        #expect(defaultEditor.arguments == [expectedPath])

        let missingFallback = navigator.invocation(for: target, preferredIDE: .androidStudio, installedApps: [:])
        #expect(missingFallback.ide == .systemDefault)
        #expect(missingFallback.executablePath == "/usr/bin/open")
        #expect(missingFallback.arguments == [expectedPath])

        for inv in [android, intellij, xcode, vsCode, defaultEditor, missingFallback] {
            #expect(!inv.executablePath.contains("/sh"))
            #expect(!inv.executablePath.contains("/zsh"))
            #expect(!inv.arguments.contains("-c"))
        }
    }

    @Test("Rejects oversized files above 4 MiB")
    func rejectsOversizedFile() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let bigURL = root.appendingPathComponent("Big.kt")
        let data = Data(repeating: 0x61, count: SourceNavigator.maxByteCount + 1)
        try data.write(to: bigURL)

        let location = try #require(SourceLocation(relativePath: "Big.kt", line: 1))
        #expect(
            navigator.verify(location, in: root)
                == .fallback(locationText: "Big.kt:1", reason: .unreadable)
        )
    }
}
