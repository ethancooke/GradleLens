import CryptoKit
import Foundation
import Testing
@testable import GradleLensCore

@Suite("Helper compatibility (7.1)")
struct HelperCompatibilityTests {
    @Test("Bundled bootstrap pins the complete collector before adding it to the classpath")
    func bundledBootstrapGuardsCompatibility() throws {
        let script = CaptureScriptInstaller.bundledScript()
        let jar = CaptureScriptInstaller.bundledCollectorJar()
        #expect(!jar.isEmpty)
        let digest = SHA256.hash(data: jar).map { String(format: "%02x", $0) }.joined()
        let pin = try #require(script.range(of: "def expectedDigest = '\(digest)'"))
        let load = try #require(script.range(of: "classpath files(collectorJar)"))
        #expect(pin.lowerBound < load.lowerBound)
        #expect(script.contains("siblingJar"))
        #expect(script.contains("homeJar"))
    }

    @Test("Parses Java major versions accurately including legacy 1.8 and unknown strings")
    func parsesJavaMajorVersions() {
        #expect(RuntimeCompatibility.parseJavaMajor("21.0.10") == 21)
        #expect(RuntimeCompatibility.parseJavaMajor("21") == 21)
        #expect(RuntimeCompatibility.parseJavaMajor("25-ea") == 25)
        #expect(RuntimeCompatibility.parseJavaMajor("17.0.19") == 17)
        #expect(RuntimeCompatibility.parseJavaMajor("11.0.22+7") == 11)
        #expect(RuntimeCompatibility.parseJavaMajor("1.8.0_402") == 8)
        #expect(RuntimeCompatibility.parseJavaMajor("  21.0.5  ") == 21)
        #expect(RuntimeCompatibility.parseJavaMajor(nil) == nil)
        #expect(RuntimeCompatibility.parseJavaMajor("") == nil)
        #expect(RuntimeCompatibility.parseJavaMajor("unknown") == nil)
    }

    @Test("RuntimeCompatibility maps JDK 21, JDK 17, unknown JVM, damaged/missing helper, and excluded states")
    func compatibilityMatrix() {
        let installed = CaptureInstallStatus(
            path: "/h/init.d/gradlelens.init.gradle",
            installed: true,
            matchesBundled: true,
            legacy: false,
            jarPath: "/h/gradlelens/gradlelens-collector.jar"
        )
        let interrupted = CaptureInstallStatus(
            path: "/h/init.d/gradlelens.init.gradle",
            installed: true,
            matchesBundled: false,
            legacy: false,
            jarPath: "/h/gradlelens/gradlelens-collector.jar",
            interrupted: true,
            conflict: "A previous helper install or update did not finish cleanly."
        )
        let modified = CaptureInstallStatus(
            path: "/h/init.d/gradlelens.init.gradle",
            installed: true,
            matchesBundled: false,
            legacy: false,
            jarPath: "/h/gradlelens/gradlelens-collector.jar",
            interrupted: false,
            conflict: "gradlelens-collector.jar differs from the bundled copy."
        )
        let legacy = CaptureInstallStatus(
            path: "/h/init.d/gradlelens.init.gradle.kts",
            installed: true,
            matchesBundled: false,
            legacy: true,
            jarPath: "/h/gradlelens/gradlelens-collector.jar"
        )

        func makeRecord(jdk: String?) -> BuildRecord {
            var context = RunContext(basis: .span)
            context.source = .automatic
            context.schema = 2
            context.collectorVersion = "0.5.0"
            context.jdk = jdk
            return BuildRecord(
                projectID: "p",
                startedAt: Date(timeIntervalSince1970: 100),
                duration: 1,
                outcome: .succeeded,
                requestedTasks: ["help"],
                gradleVersion: "9.8.2",
                context: context
            )
        }

        let jdk21 = CaptureHealth(history: [makeRecord(jdk: "21.0.10")], status: installed, included: true, wrapper: nil, missing: false, review: false, issues: [])
        #expect(jdk21.compatibility.status == .compatible)
        #expect(jdk21.compatibility.observedJVMMajor == 21)

        let jdk25 = CaptureHealth(history: [makeRecord(jdk: "25.0.1")], status: installed, included: true, wrapper: nil, missing: false, review: false, issues: [])
        #expect(jdk25.compatibility.status == .compatible)
        #expect(jdk25.compatibility.observedJVMMajor == 25)

        let jdk17 = CaptureHealth(history: [makeRecord(jdk: "17.0.19")], status: installed, included: true, wrapper: nil, missing: false, review: false, issues: [])
        #expect(jdk17.compatibility.status == .incompatibleJVM)
        #expect(jdk17.compatibility.observedJVMMajor == 17)
        #expect(jdk17.needsAttention)
        #expect(jdk17.recoveryAction?.title == "Switch daemon JVM to Java 21+")

        let unknown = CaptureHealth(history: [], status: installed, included: true, wrapper: nil, missing: false, review: false, issues: [])
        #expect(unknown.compatibility.status == .unknownJVM)
        #expect(unknown.compatibility.observedJVM == nil)
        #expect(unknown.compatibility.detail.contains("./gradlew --version"))

        let missingJar = CaptureHealth(history: [], status: interrupted, included: true, wrapper: nil, missing: false, review: false, issues: [])
        #expect(missingJar.compatibility.status == .helperDamaged)
        #expect(missingJar.compatibility.recoveryAction?.title == "Repair helper in Settings")

        let damagedJar = CaptureHealth(history: [], status: modified, included: true, wrapper: nil, missing: false, review: false, issues: [])
        #expect(damagedJar.compatibility.status == .helperDamaged)
        #expect(damagedJar.compatibility.recoveryAction?.title == "Review helper in Settings")

        let legacyHelper = CaptureHealth(history: [], status: legacy, included: true, wrapper: nil, missing: false, review: false, issues: [])
        #expect(legacyHelper.compatibility.status == .helperDamaged)
        #expect(legacyHelper.compatibility.recoveryAction?.title == "Update helper in Settings")

        let off = CaptureHealth(history: [], status: nil, included: true, wrapper: nil, missing: false, review: false, issues: [])
        #expect(off.compatibility.status == .helperUnavailable)
        #expect(off.compatibility.recoveryAction?.kind == .openSettings)

        let excluded = CaptureHealth(history: [makeRecord(jdk: "21.0.10")], status: installed, included: false, wrapper: nil, missing: false, review: false, issues: [])
        #expect(excluded.compatibility.status == .excluded)
        #expect(excluded.compatibility.recoveryAction?.kind == .manageProjects)
    }

    @Test("Real Gradle compatibility lab preserves exit codes, outputs, and report counts across JDK 17 and 21")
    func realGradleCompatibilityLab() async throws {
        let env = ProcessInfo.processInfo.environment
        let requireLab = env["GRADLELENS_REQUIRE_LAB"] == "1"
        let labPath = env["GRADLELENS_HELPER_COMPAT_LAB"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !labPath.isEmpty else {
            if requireLab {
                Issue.record("GRADLELENS_REQUIRE_LAB=1 requires GRADLELENS_HELPER_COMPAT_LAB to be set to an existing directory.")
            }
            return
        }
        var labIsDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: labPath, isDirectory: &labIsDir), labIsDir.boolValue else {
            Issue.record("GRADLELENS_HELPER_COMPAT_LAB does not point to an existing directory: \(labPath)")
            return
        }
        let lab = URL(fileURLWithPath: labPath, isDirectory: true)
        let summaryURL = lab.appendingPathComponent("summary.json")
        let summaryData = try Data(contentsOf: summaryURL)
        let summary = try #require(JSONSerialization.jsonObject(with: summaryData) as? [String: Any])
        let results = try #require(summary["results"] as? [[String: Any]])
        #expect(results.count == 32)

        for entry in results {
            let jdk = try #require(entry["jdk"] as? String)
            let mode = try #require(entry["mode"] as? String)
            let task = try #require(entry["task"] as? String)
            let exitCode = try #require(entry["exitCode"] as? Int)
            let expectedExitCode = try #require(entry["expectedExitCode"] as? Int)
            let reportCount = try #require(entry["reportCount"] as? Int)
            let expectedReportCount = try #require(entry["expectedReportCount"] as? Int)
            let markerPresent = try #require(entry["markerPresent"] as? Bool)
            let errorMarkers = try #require(entry["errorMarkersFound"] as? [String])

            let label = "\(jdk)/\(mode)/\(task)"
            #expect(exitCode == expectedExitCode, "\(label): exit \(exitCode) != \(expectedExitCode)")
            #expect(reportCount == expectedReportCount, "\(label): reports \(reportCount) != \(expectedReportCount)")
            #expect(errorMarkers.isEmpty, "\(label): unexpected error markers \(errorMarkers)")
            if task == "help" {
                #expect(exitCode == 0, "\(label): help must exit 0")
            } else if task == "failNow" {
                #expect(exitCode != 0, "\(label): failNow must exit non-zero")
                #expect(markerPresent, "\(label): missing FAIL_MARKER in log")
            }
        }

        // Index captured reports from jdk21/included-working for both help and failNow.
        for task in ["help", "failNow"] {
            let scenarioRoot = lab.appendingPathComponent("captured/jdk21-included-working-\(task)", isDirectory: true)
            let store = try BuildHistoryStore.inMemory()
            let project = GradleProject(rootPath: scenarioRoot.path, name: "CompatLab-\(task)", lastOpenedAt: .now, source: .manual)
            try await store.upsertProject(project)
            let (result, _) = try await BuildIndexer().index(project: project, store: store)
            #expect(result.imported == 1, "jdk21-included-working-\(task): expected 1 imported run")
            #expect(result.issues.isEmpty, "jdk21-included-working-\(task): unexpected issues \(result.issues)")
            let record = try #require(try await store.builds(forProjectID: project.id).first)
            #expect(record.outcome == (task == "help" ? .succeeded : .failed))
            #expect(RuntimeCompatibility.parseJavaMajor(record.context.jdk) == 21)
        }
    }
}
