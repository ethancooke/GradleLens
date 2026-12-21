import Foundation
import Testing
@testable import GradleLensCore

@Suite("Capture installation and recovery")
struct CaptureInstallerRecoveryTests {
    private func makeTempHome() throws -> (URL, [String: String], CaptureScriptInstaller) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("GradleLens-install-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let gradleHome = root.appendingPathComponent(".gradle", isDirectory: true)
        let env = ["GRADLE_USER_HOME": gradleHome.path]
        let installer = CaptureScriptInstaller(homeDirectory: root, environment: env)
        return (root, env, installer)
    }

    @Test("Fresh install deploys bootstrap and JAR while preserving unrelated init scripts and project choices")
    func freshInstallPreservesExistingFiles() throws {
        let (root, _, installer) = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: root) }

        let unrelatedInit = installer.installURL().deletingLastPathComponent().appendingPathComponent("company-mirror.gradle")
        try FileManager.default.createDirectory(at: unrelatedInit.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "// unrelated user script\n".write(to: unrelatedInit, atomically: true, encoding: .utf8)

        let project = root.appendingPathComponent("my-app", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try installer.syncIncludedProjects([project.path])

        let before = installer.status()
        #expect(!before.installed && !before.matchesBundled && !before.legacy && !before.interrupted && before.conflict == nil)

        try installer.install()
        let after = installer.status()
        #expect(after.installed && after.matchesBundled && !after.legacy && !after.interrupted && after.conflict == nil)
        #expect(FileManager.default.fileExists(atPath: installer.installURL().path))
        #expect(FileManager.default.fileExists(atPath: installer.collectorJarURL().path))
        #expect(try String(contentsOf: unrelatedInit, encoding: .utf8) == "// unrelated user script\n")
        #expect(installer.includesProject(project.path))
    }

    @Test("Recognized legacy .init.gradle.kts upgrades cleanly to Groovy bootstrap + JAR and keeps project list")
    func upgradesRecognizedLegacyScript() throws {
        let (root, _, installer) = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: root) }

        let legacySnapshot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Scripts/Probes/packaging-lab/gradlelens-legacy.init.gradle.kts")
        let legacyBytes = try Data(contentsOf: legacySnapshot)

        let initDir = installer.installURL().deletingLastPathComponent()
        try FileManager.default.createDirectory(at: initDir, withIntermediateDirectories: true)
        try legacyBytes.write(to: installer.legacyInstallURL())

        let unrelated = initDir.appendingPathComponent("keep-me.gradle.kts")
        try "// keep\n".write(to: unrelated, atomically: true, encoding: .utf8)
        let project = root.appendingPathComponent("shop", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try installer.syncIncludedProjects([project.path])

        let status = installer.status()
        #expect(status.installed && !status.matchesBundled && status.legacy && !status.interrupted && status.conflict == nil)
        #expect(status.path == installer.legacyInstallURL().path)

        // Fresh install refuses when legacy helper exists; reinstall/upgrade performs migration cleanly.
        #expect(throws: GradleLensError.self) { try installer.install() }
        try installer.reinstall()

        let upgraded = installer.status()
        #expect(upgraded.installed && upgraded.matchesBundled && !upgraded.legacy && !upgraded.interrupted && upgraded.conflict == nil)
        #expect(!FileManager.default.fileExists(atPath: installer.legacyInstallURL().path))
        #expect(FileManager.default.fileExists(atPath: installer.installURL().path))
        #expect(FileManager.default.fileExists(atPath: installer.collectorJarURL().path))
        #expect(try String(contentsOf: unrelated, encoding: .utf8) == "// keep\n")
        #expect(installer.includesProject(project.path))
    }

    @Test("Interrupted fresh install and interrupted upgrade roll back cleanly without leaving residue")
    func rollbackOnInterruptedInstallAndUpgrade() throws {
        let (root, _, installer) = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: root) }

        // 1. Interrupted fresh install at each fault point leaves clean absent state.
        for fault in [CaptureScriptInstaller.FaultPoint.afterStageJar, .afterSwapJar, .afterSwapBootstrap] {
            #expect(throws: GradleLensError.self) {
                try installer.performInstall(environment: nil, fault: fault)
            }
            let status = installer.status()
            #expect(!status.installed && !status.interrupted && status.conflict == nil)
            #expect(!FileManager.default.fileExists(atPath: installer.installURL().path))
            #expect(!FileManager.default.fileExists(atPath: installer.collectorJarURL().path))
        }

        // 2. Interrupted upgrade from recognized legacy .init.gradle.kts restores the legacy script intact.
        let legacySnapshot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Scripts/Probes/packaging-lab/gradlelens-legacy.init.gradle.kts")
        let legacyBytes = try Data(contentsOf: legacySnapshot)
        try FileManager.default.createDirectory(at: installer.installURL().deletingLastPathComponent(), withIntermediateDirectories: true)
        try legacyBytes.write(to: installer.legacyInstallURL())

        for fault in [CaptureScriptInstaller.FaultPoint.afterStageJar, .afterSwapJar, .afterSwapBootstrap] {
            #expect(throws: GradleLensError.self) {
                try installer.performReinstall(environment: nil, fault: fault)
            }
            let status = installer.status()
            #expect(status.legacy && !status.matchesBundled && !status.interrupted)
            #expect(try Data(contentsOf: installer.legacyInstallURL()) == legacyBytes)
            #expect(!FileManager.default.fileExists(atPath: installer.installURL().path))
            #expect(!FileManager.default.fileExists(atPath: installer.collectorJarURL().path))
        }
    }

    @Test("Detects and repairs an interrupted half-installed state")
    func repairsInterruptedHalfState() throws {
        let (root, _, installer) = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: root) }

        try installer.install()
        // Simulate an interrupted manual delete or crash leaving only the bootstrap without its JAR.
        try FileManager.default.removeItem(at: installer.collectorJarURL())

        let broken = installer.status()
        #expect(broken.installed && !broken.matchesBundled && broken.interrupted)
        #expect(broken.conflict?.contains("did not finish cleanly") == true)

        let health = CaptureHealth(
            history: [],
            status: broken,
            included: true,
            wrapper: nil,
            missing: false,
            review: false,
            issues: []
        )
        #expect(health.state == .outdated && health.needsAttention)
        #expect(health.recoveryAction?.title == "Repair helper in Settings")

        try installer.reinstall()
        let repaired = installer.status()
        #expect(repaired.installed && repaired.matchesBundled && !repaired.interrupted && repaired.conflict == nil)
    }

    @Test("Explains conflicts clearly and refuses to overwrite modified or symlinked artifacts")
    func explainsConflictsAndRefusesOverwrite() throws {
        let (root, _, installer) = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: root) }

        try installer.install()

        // 1. Modified JAR -> explains conflict naming gradlelens-collector.jar, refuses reinstall and uninstall.
        let modifiedJar = Data("custom-jar-bytes".utf8)
        try modifiedJar.write(to: installer.collectorJarURL())
        let jarConflict = installer.status()
        #expect(jarConflict.installed && !jarConflict.matchesBundled && !jarConflict.legacy && !jarConflict.interrupted)
        #expect(jarConflict.conflict?.contains(CaptureScriptInstaller.collectorJarFileName) == true)
        #expect(throws: GradleLensError.self) { try installer.reinstall() }
        #expect(throws: GradleLensError.self) { try installer.uninstall() }
        #expect(try Data(contentsOf: installer.collectorJarURL()) == modifiedJar)

        // Restore valid JAR, then inject an unrecognized legacy .init.gradle.kts alongside.
        try CaptureScriptInstaller.bundledCollectorJar().write(to: installer.collectorJarURL())
        try "// user custom kts\n".write(to: installer.legacyInstallURL(), atomically: true, encoding: .utf8)
        let legacyConflict = installer.status()
        #expect(legacyConflict.conflict?.contains(CaptureScriptInstaller.legacyFileName) == true)
        #expect(throws: GradleLensError.self) { try installer.reinstall() }
        #expect(throws: GradleLensError.self) { try installer.uninstall() }
        #expect(try String(contentsOf: installer.legacyInstallURL(), encoding: .utf8) == "// user custom kts\n")

        // Remove custom kts, symlink JAR -> explains symlink conflict and preserves target.
        try FileManager.default.removeItem(at: installer.legacyInstallURL())
        let externalJar = root.appendingPathComponent("external.jar")
        try CaptureScriptInstaller.bundledCollectorJar().write(to: externalJar)
        try FileManager.default.removeItem(at: installer.collectorJarURL())
        try FileManager.default.createSymbolicLink(at: installer.collectorJarURL(), withDestinationURL: externalJar)
        let linkConflict = installer.status()
        #expect(linkConflict.conflict?.contains("symlink") == true)
        #expect(throws: GradleLensError.self) { try installer.reinstall() }
        #expect(throws: GradleLensError.self) { try installer.uninstall() }
        #expect(try Data(contentsOf: externalJar) == CaptureScriptInstaller.bundledCollectorJar())
    }

    @Test("Removal trashes bootstrap and JAR while preserving project choices and unrelated init scripts")
    func uninstallPreservesProjectChoicesAndUnrelatedScripts() throws {
        let (root, _, installer) = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: root) }

        let project = root.appendingPathComponent("demo", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try installer.install()
        try installer.syncIncludedProjects([project.path])

        let unrelated = installer.installURL().deletingLastPathComponent().appendingPathComponent("other-tool.gradle")
        try "// other tool\n".write(to: unrelated, atomically: true, encoding: .utf8)

        try installer.uninstall()

        let after = installer.status()
        #expect(!after.installed && !after.matchesBundled && !after.interrupted && after.conflict == nil)
        #expect(!FileManager.default.fileExists(atPath: installer.installURL().path))
        #expect(!FileManager.default.fileExists(atPath: installer.collectorJarURL().path))
        #expect(installer.includesProject(project.path))
        #expect(try String(contentsOf: unrelated, encoding: .utf8) == "// other tool\n")
    }

    @Test("Recognized previous Groovy bootstrap digest upgrades cleanly without conflict")
    func upgradesPreviousGroovyBootstrap() throws {
        let (root, _, installer) = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: root) }

        let previousBootstrap = """
        initscript {
            def homeJar = new File(gradle.gradleUserHomeDir, 'gradlelens/gradlelens-collector.jar')
            def siblingJar = initscript.sourceFile != null
                ? new File(initscript.sourceFile.parentFile, 'gradlelens-collector.jar')
                : null
            def collectorJar = (siblingJar != null && siblingJar.isFile()) ? siblingJar : homeJar
            if (collectorJar.isFile()) {
                dependencies {
                    classpath files(collectorJar)
                }
            }
        }

        def homeJar = new File(gradle.gradleUserHomeDir, 'gradlelens/gradlelens-collector.jar')
        def siblingJar = initscript.sourceFile != null
            ? new File(initscript.sourceFile.parentFile, 'gradlelens-collector.jar')
            : null
        def collectorJar = (siblingJar != null && siblingJar.isFile()) ? siblingJar : homeJar
        if (collectorJar.isFile()) {
            apply plugin: initscript.classLoader.loadClass('com.gradlelens.collector.GradleLensPlugin')
        }

        """
        let initDir = installer.installURL().deletingLastPathComponent()
        let jarDir = installer.collectorJarURL().deletingLastPathComponent()
        try FileManager.default.createDirectory(at: initDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: jarDir, withIntermediateDirectories: true)
        try Data(previousBootstrap.utf8).write(to: installer.installURL())
        try CaptureScriptInstaller.bundledCollectorJar().write(to: installer.collectorJarURL())

        let before = installer.status()
        #expect(before.installed && !before.matchesBundled && before.legacy && !before.interrupted && before.conflict == nil)

        try installer.reinstall()
        let after = installer.status()
        #expect(after.installed && after.matchesBundled && !after.legacy && !after.interrupted && after.conflict == nil)
    }
}
