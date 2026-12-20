import CryptoKit
import Foundation
import Testing
@testable import GradleLensCore

@Suite("Input tracing")
struct BuildTraceTests {
    private func script(_ name: String = "build.gradle.kts", _ text: String, markers: [BuildTrace.Marker] = []) -> BuildTrace.Script {
        .init(file: name, sha256: Data(SHA256.hash(data: Data(text.utf8))).base64EncodedString(), markers: markers)
    }

    @Test func refuseStaleOrLinkedSources() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let text = "plugins {}\nval mode = providers.gradleProperty(\"mode\")\n"
        let source = script("build.gradle.kts", text)
        let url = dir.appendingPathComponent(source.file)
        try text.write(to: url, atomically: true, encoding: .utf8)
        let lines = try source.verifiedLines(project: dir.path, around: 2)
        #expect(lines[1].hasPrefix("› 2"))
        #expect(throws: GradleLensError.self) { try source.verifiedLines(project: dir.path, around: 999) }
        try "changed".write(to: url, atomically: true, encoding: .utf8)
        #expect(throws: GradleLensError.self) { try source.verifiedLines(project: dir.path, around: 1) }
        let original = dir.appendingPathComponent("original")
        try text.write(to: original, atomically: true, encoding: .utf8)
        try fm.removeItem(at: url)
        try fm.createSymbolicLink(at: url, withDestinationURL: original)
        #expect(throws: GradleLensError.self) { try source.verifiedLines(project: dir.path, around: 1) }
    }

    @Test func refuseInvalidTraceMetadata() {
        for name in ["../build.gradle", "module/../../settings.gradle", "gradle.properties", "/build.gradle", "settings.gradle\n"] {
            #expect(BuildTrace(properties: [], scripts: [script(name, "a")]) == nil)
        }
        for name in ["keyPassword", "API_TOKEN", "credentials", "authHeader", "name=secret", "name/path", "a\nb"] {
            #expect(!BuildTrace.safeName(name))
        }
        #expect(BuildTrace.safeName("android.enableFeature"))
        #expect(BuildTrace(properties: nil, scripts: []) == nil)
        #expect(BuildTrace(properties: [], scripts: [script("app/build.gradle.kts", "x")]) != nil)
    }

    private func detail(_ trace: BuildTrace?) -> BuildDetail {
        let run = BuildRecord(projectID: "test", startedAt: .now, duration: 1, outcome: .succeeded, requestedTasks: ["check"])
        let summary = ProfileSummary(totalBuildTime: 1, startup: 0, settingsAndBuildSrc: 0, loadingProjects: 0,
                                     configuringProjects: 0, artifactTransforms: 0, taskExecution: 1)
        return BuildDetail(record: run, report: ProfileReport(sourcePath: "", startedAt: run.startedAt, requestedTasks: ["check"],
            summary: summary, configuration: [], dependencyResolution: [], artifactTransforms: [], projectTotals: [], tasks: [], trace: trace))
    }

    @Test func missingEvidenceAndMovedRules() throws {
        let earlier = script("build.gradle", "old", markers: [.init(kind: "dependsOn", name: "render", line: 1)])
        let later = script("build.gradle", "new", markers: [.init(kind: "dependsOn", name: "render", line: 10)])
        let before = detail(BuildTrace(properties: ["edition"], scripts: [earlier]))
        let after = detail(BuildTrace(properties: ["edition"], scripts: [later]))
        let plain = detail(nil)
        let legacy = try JSONDecoder().decode(BuildDetail.self, from: JSONEncoder().encode(plain))
        #expect(legacy.report?.trace == nil)
        #expect(TraceFinding.compare(legacy, after).isEmpty)
        #expect(TraceFinding.compare(after, legacy).isEmpty)
        #expect(TraceFinding.compare(before, after).map(\.kind) == [.script])
        #expect(TraceFinding.compare(after, after).isEmpty)
    }
}
