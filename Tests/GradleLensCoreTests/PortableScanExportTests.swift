import Foundation
import Testing
@testable import GradleLensCore

@Suite("Portable scan exporter")
struct PortableScanExportTests {
    private let exporter = PortableScanExporter()

    @Test("Default sanitized single-run export strips local paths, git, trace, and dependency graphs")
    func defaultSanitizedSingleRunExport() throws {
        let detail = makeRichBuildDetail(
            id: UUID(uuidString: "11111111-2222-4333-8444-555555555555")!,
            projectID: "/Users/alice/dev/secret-repo",
            scanPath: "/Users/alice/dev/secret-repo/.gradle/gradlelens/runs/run-1.json",
            profilePath: "/Users/alice/dev/secret-repo/build/reports/profile/profile-1.html",
            startedAt: Date(timeIntervalSince1970: 1_787_000_000),
            duration: 4.25,
            outcome: .failed,
            directory: "/Users/alice/dev/secret-repo/app",
            failure: "org.gradle.api.tasks.TaskExecutionException: secret message at /Users/alice/dev/secret-repo/build.gradle",
            gitBranch: "feature/confidential-pricing",
            gitCommit: "abcdef0123456789abcdef0123456789abcdef01",
            tasks: [
                ProfileTask(
                    path: ":app:compileKotlin",
                    duration: 2.1,
                    result: .executed,
                    startOffset: 0.2,
                    reasons: ["Input changed"],
                    changedInputs: ["edition"]
                ),
                ProfileTask(
                    path: ":app:test",
                    duration: 1.4,
                    result: .failed,
                    startOffset: 2.3
                ),
            ]
        )

        let preview = try exporter.preview(
            run: detail,
            tags: ["nightly", "slow-checkout"],
            trigger: "manual"
        )
        let data = try exporter.exportData(from: preview)
        let json = try #require(String(data: data, encoding: .utf8))
        let decoded = try PortableScanExporter.makeDecoder().decode(PortableScanBundle.self, from: data)

        #expect(decoded.schemaVersion == PortableScanBundle.currentSchemaVersion)
        #expect(decoded.kind == .singleRun)
        #expect(decoded.privateDiagnosticsExcluded == true)
        #expect(decoded.selection == .defaultSanitized)
        #expect(decoded.runs.count == 1)

        let run = try #require(decoded.runs.first)
        #expect(run.id == detail.record.id)
        #expect(run.projectLabel == "secret-repo")
        #expect(run.duration == 4.25)
        #expect(run.outcome == .failed)
        #expect(run.gitBranch == nil)
        #expect(run.gitCommit == nil)
        #expect(run.context.directory == "")
        #expect(run.context.failure == nil)
        #expect(run.tags == ["nightly", "slow-checkout"])
        #expect(run.trigger == "manual")

        let report = try #require(run.report)
        #expect(report.sourcePath == "")
        #expect(report.tasks.count == 2)
        #expect(report.trace == nil)
        #expect(report.dependencyGraphs == nil)
        #expect(report.testExecutions?.count == 1)

        #expect(!json.contains("/Users/alice"))
        #expect(!json.contains("alice"))
        #expect(!json.contains("scanPath"))
        #expect(!json.contains("profilePath"))
        #expect(!json.contains("profile-1.html"))
        #expect(!json.contains("run-1.json"))
        #expect(!json.contains("confidential-pricing"))
        #expect(!json.contains("abcdef0123456789"))
        #expect(!json.contains("secret message"))
        #expect(!json.contains("com.internal:billing-engine"))
        #expect(!json.contains("internalFlag"))
        #expect(preview.estimatedBytes == data.count)
    }

    @Test("Allowlisted exception class and safe relative directory survive sanitization")
    func preservesAllowlistedExceptionAndRelativeDirectory() throws {
        let detail = makeRichBuildDetail(
            id: UUID(),
            projectID: "/Users/alice/dev/my-app",
            scanPath: "/Users/alice/dev/my-app/scan.json",
            profilePath: nil,
            startedAt: Date(timeIntervalSince1970: 1_787_000_010),
            duration: 2.0,
            outcome: .failed,
            directory: "modules/core",
            failure: "org.gradle.api.GradleScriptException",
            gitBranch: nil,
            gitCommit: nil,
            tasks: [
                ProfileTask(path: ":core:compileKotlin", duration: 1.0, result: .failed, startOffset: 0.1)
            ]
        )

        let preview = try exporter.preview(run: detail)
        let run = try #require(preview.bundle.runs.first)
        #expect(run.projectLabel == "my-app")
        #expect(run.context.directory == "modules/core")
        #expect(run.context.failure == "GradleScriptException")
        #expect(preview.redactionsApplied.contains("Failure details restricted to allowlisted exception class"))

        let traversalDetail = makeRichBuildDetail(
            id: UUID(),
            projectID: "/Users/alice",
            scanPath: nil,
            profilePath: nil,
            startedAt: Date(timeIntervalSince1970: 1_787_000_020),
            duration: 1.0,
            outcome: .succeeded,
            directory: "../outside/secret",
            failure: nil,
            gitBranch: nil,
            gitCommit: nil,
            tasks: []
        )
        let traversalPreview = try exporter.preview(run: traversalDetail)
        let traversalRun = try #require(traversalPreview.bundle.runs.first)
        #expect(traversalRun.projectLabel == "project")
        #expect(traversalRun.context.directory == "")
        #expect(traversalPreview.redactionsApplied.contains("User home directory path removed from project label"))
        #expect(traversalPreview.redactionsApplied.contains("Absolute or unsafe working directory paths removed"))
    }

    @Test("Comparison export round-trips cleanly and reproduces BuildComparator findings without a checkout")
    func comparisonExportRoundTrips() throws {
        let baseID = UUID(uuidString: "aaaaaaaa-0000-4000-8000-000000000001")!
        let candID = UUID(uuidString: "bbbbbbbb-0000-4000-8000-000000000002")!

        let baseline = makeRichBuildDetail(
            id: baseID,
            projectID: "/Users/alice/work/shop-app",
            scanPath: "/Users/alice/work/shop-app/.gradle/gradlelens/runs/a.json",
            profilePath: nil,
            startedAt: Date(timeIntervalSince1970: 1_787_000_100),
            duration: 3.0,
            outcome: .succeeded,
            directory: "services",
            failure: nil,
            gitBranch: "main",
            gitCommit: "1111111111111111111111111111111111111111",
            tasks: [
                ProfileTask(path: ":api:compileKotlin", duration: 0.2, result: .fromCache, startOffset: 0.1),
                ProfileTask(path: ":api:jar", duration: 0.5, result: .upToDate, startOffset: 0.4),
            ]
        )

        let candidate = makeRichBuildDetail(
            id: candID,
            projectID: "/Users/alice/work/shop-app",
            scanPath: "/Users/alice/work/shop-app/.gradle/gradlelens/runs/b.json",
            profilePath: nil,
            startedAt: Date(timeIntervalSince1970: 1_787_000_200),
            duration: 5.5,
            outcome: .succeeded,
            directory: "services",
            failure: nil,
            gitBranch: "main",
            gitCommit: "2222222222222222222222222222222222222222",
            tasks: [
                ProfileTask(
                    path: ":api:compileKotlin",
                    duration: 2.7,
                    result: .executed,
                    startOffset: 0.1,
                    reasons: ["Input property 'target' changed"],
                    changedInputs: ["target"]
                ),
                ProfileTask(path: ":api:jar", duration: 0.5, result: .upToDate, startOffset: 2.9),
            ]
        )

        let originalComparison = BuildComparator().compare(baseline: baseline, candidate: candidate)

        let preview = try exporter.preview(
            baseline: baseline,
            candidate: candidate,
            baselineTags: ["baseline"],
            candidateTags: ["candidate"],
            baselineTrigger: "terminal",
            candidateTrigger: "terminal"
        )
        #expect(preview.kind == .comparison)
        #expect(preview.runCount == 2)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gradlelens-export-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let exportURL = tempDir.appendingPathComponent(preview.suggestedFilename)
        try exporter.exportFile(from: preview, to: exportURL)

        // Default overwrite=false refuses to clobber an existing file.
        #expect(throws: GradleLensError.self) {
            try exporter.exportFile(from: preview, to: exportURL)
        }

        // Simulate opening the exported JSON on a second Mac with no original checkout.
        let diskData = try Data(contentsOf: exportURL)
        let decoded = try PortableScanExporter.makeDecoder().decode(PortableScanBundle.self, from: diskData)
        #expect(decoded.kind == .comparison)
        #expect(decoded.runs.count == 2)

        let reconstructed = decoded.runs.map { run in
            BuildDetail(
                record: BuildRecord(
                    id: run.id,
                    projectID: run.projectLabel,
                    startedAt: run.startedAt,
                    duration: run.duration,
                    outcome: run.outcome,
                    requestedTasks: run.requestedTasks,
                    gradleVersion: run.gradleVersion,
                    gitBranch: run.gitBranch,
                    gitCommit: run.gitCommit,
                    context: run.context
                ),
                report: run.report
            )
        }

        let importedComparison = BuildComparator().compare(
            baseline: reconstructed[0],
            candidate: reconstructed[1]
        )

        #expect(importedComparison.canCompareDuration == originalComparison.canCompareDuration)
        #expect(importedComparison.durationDelta == originalComparison.durationDelta)
        #expect(importedComparison.cacheFlips.count == originalComparison.cacheFlips.count)
        #expect(importedComparison.cacheFlips.map(\.path) == originalComparison.cacheFlips.map(\.path))
        #expect(importedComparison.cacheFlips.first?.reuseExplanation?.changedInputs == ["target"])
        #expect(importedComparison.sharedTaskDeltas.count == originalComparison.sharedTaskDeltas.count)
        #expect(importedComparison.appeared.isEmpty)
        #expect(importedComparison.disappeared.isEmpty)
    }

    @Test("Opting in and out of sections updates preview items, redactions, and exported JSON")
    func optInAndOutSelectionUpdatesOutput() throws {
        let detail = makeRichBuildDetail(
            id: UUID(),
            projectID: "/Users/alice/dev/demo",
            scanPath: "/Users/alice/dev/demo/scan.json",
            profilePath: nil,
            startedAt: Date(timeIntervalSince1970: 1_787_000_300),
            duration: 2.5,
            outcome: .succeeded,
            directory: "",
            failure: nil,
            gitBranch: "release/2.0",
            gitCommit: "deadbeefdeadbeefdeadbeefdeadbeefdeadbeef",
            tasks: [
                ProfileTask(path: ":app:build", duration: 1.0, result: .executed, startOffset: 0.1)
            ]
        )

        let optInSelection = PortableScanSelection(
            includeTaskTimings: true,
            includeTraceMetadata: true,
            includeTestMetadata: true,
            includeDependencyGraphs: true,
            includeGitMetadata: true,
            includeContextTags: true
        )
        let optInPreview = try exporter.preview(
            run: detail,
            tags: ["release"],
            trigger: "cli",
            selection: optInSelection
        )
        let optInData = try exporter.exportData(from: optInPreview)
        let optInDecoded = try PortableScanExporter.makeDecoder().decode(PortableScanBundle.self, from: optInData)
        let optInRun = try #require(optInDecoded.runs.first)

        #expect(optInRun.gitBranch == "release/2.0")
        #expect(optInRun.gitCommit == "deadbeefdeadbeefdeadbeefdeadbeefdeadbeef")
        #expect(optInRun.report?.trace?.properties == ["internalFlag"])
        #expect(optInRun.report?.dependencyGraphs?.count == 1)
        #expect(optInRun.report?.testExecutions?.count == 1)
        #expect(optInRun.report?.tasks.count == 1)
        #expect(optInRun.tags == ["release"])
        #expect(optInRun.trigger == "cli")
        #expect(!optInPreview.redactionsApplied.contains("Git branch and commit omitted"))
        #expect(!optInPreview.redactionsApplied.contains("Input and script trace omitted"))
        #expect(!optInPreview.redactionsApplied.contains("Dependency graphs omitted"))

        let minimalSelection = PortableScanSelection(
            includeTaskTimings: false,
            includeTraceMetadata: false,
            includeTestMetadata: false,
            includeDependencyGraphs: false,
            includeGitMetadata: false,
            includeContextTags: false
        )
        let minimalPreview = try exporter.preview(
            run: detail,
            tags: ["release"],
            trigger: "cli",
            selection: minimalSelection
        )
        let minimalData = try exporter.exportData(from: minimalPreview)
        let minimalDecoded = try PortableScanExporter.makeDecoder().decode(PortableScanBundle.self, from: minimalData)
        let minimalRun = try #require(minimalDecoded.runs.first)

        #expect(minimalRun.report?.tasks.isEmpty == true)
        #expect(minimalRun.report?.testExecutions == nil)
        #expect(minimalRun.report?.trace == nil)
        #expect(minimalRun.report?.dependencyGraphs == nil)
        #expect(minimalRun.gitBranch == nil)
        #expect(minimalRun.gitCommit == nil)
        #expect(minimalRun.tags.isEmpty)
        #expect(minimalRun.trigger == nil)
        #expect(minimalDecoded.privateDiagnosticsExcluded == true)
        #expect(minimalPreview.redactionsApplied.contains("Task timings and outcomes omitted"))
        #expect(minimalPreview.redactionsApplied.contains("Test metadata omitted"))
        #expect(minimalPreview.redactionsApplied.contains("Context tags and triggers omitted"))
    }

    @Test("Enforces PortableScanBundle.maxByteSize limit cleanly")
    func enforcesMaxByteSize() throws {
        #expect(PortableScanBundle.maxByteSize == 16 * 1024 * 1024)
        let boundedExporter = PortableScanExporter(maxByteSize: 4_096)
        let tasks = (0..<60).map { index in
            ProfileTask(
                path: ":module-\(index):compileKotlin",
                duration: 0.01,
                result: .executed,
                reasons: ["Input changed"]
            )
        }
        let detail = makeRichBuildDetail(
            id: UUID(),
            projectID: "/Users/alice/dev/huge",
            scanPath: nil,
            profilePath: nil,
            startedAt: Date(timeIntervalSince1970: 1_787_000_400),
            duration: 120.0,
            outcome: .succeeded,
            directory: "",
            failure: nil,
            gitBranch: nil,
            gitCommit: nil,
            tasks: tasks
        )

        let preview = try boundedExporter.preview(run: detail)
        #expect(preview.estimatedBytes > boundedExporter.maxByteSize)
        #expect(preview.exceedsMaxSize == true)

        #expect(throws: GradleLensError.self) {
            _ = try boundedExporter.exportData(from: preview)
        }

        let targetURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("should-not-exist-\(UUID().uuidString).json")
        #expect(throws: GradleLensError.self) {
            try boundedExporter.exportFile(from: preview, to: targetURL)
        }
        #expect(!FileManager.default.fileExists(atPath: targetURL.path))
    }

    @Test("Preview items accurately enumerate every included and omitted category")
    func previewItemsEnumerateAllCategories() throws {
        let detail = makeRichBuildDetail(
            id: UUID(),
            projectID: "/Users/alice/dev/catalog",
            scanPath: "/Users/alice/dev/catalog/run.json",
            profilePath: nil,
            startedAt: Date(timeIntervalSince1970: 1_787_000_500),
            duration: 1.8,
            outcome: .succeeded,
            directory: "",
            failure: nil,
            gitBranch: "main",
            gitCommit: "0123456789abcdef",
            tasks: [
                ProfileTask(path: ":app:a", duration: 0.5, result: .executed),
                ProfileTask(path: ":app:b", duration: 0.3, result: .upToDate),
                ProfileTask(path: ":app:c", duration: 0.2, result: .fromCache),
            ]
        )

        let defaultPreview = try exporter.preview(
            run: detail,
            tags: ["local", "ci-check"],
            trigger: "manual"
        )

        let byCategory = Dictionary(uniqueKeysWithValues: defaultPreview.items.map { ($0.category, $0) })
        let expectedCategories = [
            "Run summaries",
            "Task timings & outcomes",
            "Test metadata",
            "Input & script trace",
            "Dependency graphs",
            "Git branch & commit",
            "Context tags",
            "Private diagnostics",
        ]
        #expect(defaultPreview.items.map(\.category) == expectedCategories)

        #expect(byCategory["Run summaries"]?.included == true)
        #expect(byCategory["Task timings & outcomes"]?.included == true)
        #expect(byCategory["Task timings & outcomes"]?.detail == "1 run · 3 tasks")
        #expect(byCategory["Test metadata"]?.included == true)
        #expect(byCategory["Test metadata"]?.detail == "1 run · 1 test attempt")
        #expect(byCategory["Input & script trace"]?.included == false)
        #expect(byCategory["Input & script trace"]?.detail == "Omitted by default")
        #expect(byCategory["Dependency graphs"]?.included == false)
        #expect(byCategory["Dependency graphs"]?.detail == "Omitted by default")
        #expect(byCategory["Git branch & commit"]?.included == false)
        #expect(byCategory["Git branch & commit"]?.detail == "Omitted by default")
        #expect(byCategory["Context tags"]?.included == true)
        #expect(byCategory["Context tags"]?.detail == "2 tags · 1 trigger")
        #expect(byCategory["Private diagnostics"]?.included == false)
        #expect(byCategory["Private diagnostics"]?.detail == "Excluded — private diagnostics are never included in portable scans")

        let optInPreview = try exporter.preview(
            run: detail,
            tags: ["local", "ci-check"],
            trigger: "manual",
            selection: PortableScanSelection(
                includeTaskTimings: true,
                includeTraceMetadata: true,
                includeTestMetadata: true,
                includeDependencyGraphs: true,
                includeGitMetadata: true,
                includeContextTags: true
            )
        )
        let optInByCategory = Dictionary(uniqueKeysWithValues: optInPreview.items.map { ($0.category, $0) })
        #expect(optInByCategory["Input & script trace"]?.included == true)
        #expect(optInByCategory["Input & script trace"]?.detail == "1 property · 1 script")
        #expect(optInByCategory["Dependency graphs"]?.included == true)
        #expect(optInByCategory["Dependency graphs"]?.detail == "1 graph · 1 edge")
        #expect(optInByCategory["Git branch & commit"]?.included == true)
        #expect(optInByCategory["Git branch & commit"]?.detail == "Included for 1 run")
        #expect(optInByCategory["Private diagnostics"]?.included == false)
    }

    @Test("Nested paths and credentials are redacted across single-run, comparison, preview, JSON, and reimport")
    func redactsNestedPathsAndCredentialsEndToEnd() throws {
        let privatePaths = [
            "/Users/demo/My Project/PayrollMarker/secrets.txt",
            "/builds/department/ProjectMarker/settings.gradle",
            "/Users/demo/App (Internal)/MarkerThree/data.txt",
            "/Volumes/Team Share/MarkerFour/a.txt",
            #"C:\Team Share\DriveMarker\data"#,
            #"\\share\Team (Internal)\NetworkMarker\data"#,
            "file:///unknown/mount/Shared Data/UrlMarker",
        ]
        let forbidden = [
            "PayrollMarker", "ProjectMarker", "MarkerThree", "MarkerFour",
            "DriveMarker", "NetworkMarker", "UrlMarker",
            "/Users/alice",
            "/home/bob",
            "secret-checkout",
            "private-app",
            "secret-tmp",
            "fileserver",
            "alice",
            "bob",
            "file://",
            "~/dev",
            "C:\\Users",
            "C:/Users",
            "ghp_",
            "SecretToken1234567890",
            "deploy:s3cr3t",
            "s3cr3t",
            "repo.internal",
            "supersecret123",
            "tok_secret999",
            "internalSecretToken",
        ]

        let fakeHash = Data(repeating: 0xCD, count: 32).base64EncodedString()
        let unsafeTraceJSON = Data("""
        {
          "properties": [
            "internalFlag",
            "internalSecretToken",
            "/Users/alice/dev/secret-checkout",
            "api_key=supersecret123"
          ],
          "scripts": [
            {
              "file": "/Users/alice/dev/secret-checkout/build.gradle.kts",
              "sha256": "\(fakeHash)",
              "markers": [
                { "kind": "findProperty", "name": "internalFlag", "line": 3 }
              ]
            },
            {
              "file": "../secret-checkout/settings.gradle.kts",
              "sha256": "\(fakeHash)",
              "markers": [
                { "kind": "findProperty", "name": "internalFlag", "line": 1 }
              ]
            },
            {
              "file": "app/build.gradle.kts",
              "sha256": "\(fakeHash)",
              "markers": [
                { "kind": "findProperty", "name": "internalFlag", "line": 10 },
                { "kind": "findProperty", "name": "ghp_SecretToken1234567890", "line": 12 },
                { "kind": "dependsOn", "name": "/Users/alice/dev/secret-checkout:task", "line": 15 },
                { "kind": "findProperty", "name": "api_key=supersecret123", "line": 18 }
              ]
            }
          ]
        }
        """.utf8)
        let unsafeTrace = try JSONDecoder().decode(BuildTrace.self, from: unsafeTraceJSON)

        func makeLeakyDetail(id: UUID, startedAt: Date, duration: TimeInterval) -> BuildDetail {
            var context = RunContext(basis: .client)
            context.directory = "/Users/alice/dev/secret-checkout/app"
            context.jdk = "/Library/Java/JavaVirtualMachines/alice-jdk"
            context.flags = [
                "configuration cache",
                "-Ptoken=ghp_SecretToken1234567890",
                "--init-script=/Users/alice/dev/secret-checkout/init.gradle",
            ]
            context.exclusions = ["exclude /home/bob/work/private-app"]
            context.failedTasks = [":app:fail api_key=supersecret123"]
            context.collectorVersion = ReportContract.collectorVersion

            let record = BuildRecord(
                id: id,
                projectID: "/Users/alice/dev/my-app",
                startedAt: startedAt,
                duration: duration,
                outcome: .failed,
                requestedTasks: [
                    ":app:compileKotlin",
                    "file:///Users/alice/dev/secret-checkout/foo",
                ],
                gradleVersion: "9.0.0",
                profilePath: "/Users/alice/dev/secret-checkout/profile.html",
                scanPath: "/Users/alice/dev/secret-checkout/scan.json",
                gitBranch: "feature/checkout",
                gitCommit: "abcdef0123456789",
                context: context
            )

            let tasks = [
                ProfileTask(
                    path: ":app:compileKotlin",
                    duration: 1.1,
                    result: .executed,
                    startOffset: 0.1,
                    reasons: ["Input '/Users/alice/dev/secret-checkout/src/Main.kt' changed"],
                    changedInputs: ["api_key=supersecret123"],
                    cacheEligibilityReason: "read /private/var/secret-tmp/cache"
                ),
                ProfileTask(
                    path: "task /Users/alice/dev/secret-checkout",
                    duration: 0.3,
                    result: .failed,
                    rawResult: "Authorization: Bearer tok_secret999",
                    startOffset: 1.2,
                    reasons: ["fetched https://deploy:s3cr3t@repo.internal/maven"],
                    changedInputs: ["\\\\fileserver\\share\\secret-checkout"]
                ),
                ProfileTask(
                    path: "task /home/bob/work/private-app",
                    duration: 0.2,
                    result: .executed,
                    startOffset: 1.5
                ),
            ]

            let tests = privatePaths.enumerated().map { index, path in
                TestAttemptRecord(
                    taskPath: ":app:test", suiteName: "lab.Safe", className: "lab.Safe",
                    testName: "loads\(index) \(path)", attempt: 1, outcome: .passed, duration: 0.1
                )
            } + [
                TestAttemptRecord(
                    taskPath: ":app:test",
                    suiteName: "com.example.OrderTest",
                    className: "com.example.OrderTest",
                    testName: "verifiesCheckout",
                    attempt: 1,
                    outcome: .passed,
                    duration: 0.05
                ),
                TestAttemptRecord(
                    taskPath: ":app:test /Users/alice/dev/secret-checkout",
                    suiteName: "suite file:///Users/alice/dev/secret-checkout/foo",
                    className: "com.example.Bad api_key=supersecret123",
                    testName: "loads C:\\Users\\alice\\secret-checkout and ghp_SecretToken1234567890",
                    attempt: 1,
                    outcome: .failed,
                    duration: 0.12,
                    failureCount: 1
                ),
                TestAttemptRecord(
                    taskPath: ":app:test",
                    suiteName: "com.example.Auth /home/bob/work/private-app",
                    className: "com.example.Auth https://deploy:s3cr3t@repo.internal/maven",
                    testName: "sends Authorization: Bearer tok_secret999 from ~/dev/secret-checkout",
                    attempt: 2,
                    outcome: .failed,
                    duration: 0.14,
                    failureCount: 1
                ),
            ]

            let graphs = [
                ResolvedConfigurationGraph(
                    configurationPath: ":app:runtimeClasspath",
                    edges: [
                        DependencyEdge(
                            from: ":app",
                            requested: "org.junit:junit:4.13.2",
                            selected: "org.junit:junit:4.13.2",
                            selectionReasons: ["Selected by rule"]
                        ),
                    ],
                    phase: .execution
                ),
                ResolvedConfigurationGraph(
                    configurationPath: ":app:cfg /Users/alice/dev/secret-checkout",
                    edges: [
                        DependencyEdge(
                            from: "file:///Users/alice/dev/secret-checkout/foo",
                            requested: "https://deploy:s3cr3t@repo.internal/maven",
                            selected: "C:\\Users\\alice\\secret-checkout\\lib.jar",
                            conflict: true,
                            selectionReasons: [
                                "api_key=supersecret123",
                                "Authorization: Bearer tok_secret999",
                                "from /home/bob/work/private-app",
                            ]
                        ),
                    ],
                    phase: .configuration
                ),
            ]

            let report = ProfileReport(
                sourcePath: "/Users/alice/dev/secret-checkout/report.json",
                startedAt: startedAt,
                requestedTasks: [
                    ":app:compileKotlin",
                    "file:///Users/alice/dev/secret-checkout/foo",
                ],
                summary: ProfileSummary(
                    totalBuildTime: duration,
                    startup: 0.1,
                    settingsAndBuildSrc: 0.1,
                    loadingProjects: 0.1,
                    configuringProjects: 0.2,
                    artifactTransforms: 0.1,
                    taskExecution: max(0, duration - 0.6)
                ),
                configuration: [
                    NamedDuration(name: "Evaluating root project", duration: 0.2),
                    NamedDuration(name: "Evaluating /Users/alice/dev/secret-checkout", duration: 0.1),
                ],
                dependencyResolution: [
                    NamedDuration(name: "https://deploy:s3cr3t@repo.internal/maven", duration: 0.2),
                ],
                artifactTransforms: [
                    NamedDuration(name: "C:\\Users\\alice\\secret-checkout\\tx api_key=supersecret123", duration: 0.1),
                ],
                projectTotals: [
                    NamedDuration(name: ":app", duration: 0.4),
                    NamedDuration(name: "ghp_SecretToken1234567890 /home/bob/work/private-app", duration: 0.4),
                ],
                tasks: tasks,
                declaredOutcome: .failed,
                generator: "gradlelens /Users/alice/dev/secret-checkout",
                trace: unsafeTrace,
                testExecutions: tests,
                dependencyGraphs: graphs
            )

            return BuildDetail(record: record, report: report)
        }

        let tags = [
            "nightly",
            "path=/Users/alice/dev/secret-checkout",
            "ghp_SecretToken1234567890",
            "api_key=supersecret123",
        ]
        let trigger = "Authorization: Bearer tok_secret999"
        let fullSelection = PortableScanSelection(
            includeTaskTimings: true,
            includeTraceMetadata: true,
            includeTestMetadata: true,
            includeDependencyGraphs: true,
            includeGitMetadata: true,
            includeContextTags: true
        )

        let baseline = makeLeakyDetail(
            id: UUID(uuidString: "10101010-2020-4030-8040-505050505050")!,
            startedAt: Date(timeIntervalSince1970: 1_787_100_000),
            duration: 2.5
        )
        let candidate = makeLeakyDetail(
            id: UUID(uuidString: "20202020-3030-4040-8050-606060606060")!,
            startedAt: Date(timeIntervalSince1970: 1_787_100_100),
            duration: 3.1
        )

        let importer = PortableScanImporter()
        let previews = [
            try exporter.preview(run: baseline, tags: tags, trigger: trigger, selection: .defaultSanitized),
            try exporter.preview(run: baseline, tags: tags, trigger: trigger, selection: fullSelection),
            try exporter.preview(
                baseline: baseline,
                candidate: candidate,
                baselineTags: tags,
                candidateTags: tags,
                baselineTrigger: trigger,
                candidateTrigger: trigger,
                selection: fullSelection
            ),
        ]

        for (index, preview) in previews.enumerated() {
            let isFull = index >= 1
            let previewJSON = String(decoding: try PortableScanExporter.makeEncoder().encode(preview.bundle), as: UTF8.self)
            let exportedData = try exporter.exportData(from: preview)
            let exportedJSON = String(decoding: exportedData, as: UTF8.self)
            let decoded = try PortableScanExporter.makeDecoder().decode(PortableScanBundle.self, from: exportedData)
            let workspace = try importer.importData(exportedData)
            let reimportedJSON = String(decoding: try PortableScanExporter.makeEncoder().encode(workspace.bundle), as: UTF8.self)

            let surfaces = [
                ("preview.bundle", previewJSON),
                ("preview.redactionsApplied", preview.redactionsApplied.joined(separator: "\n")),
                ("exportData", exportedJSON),
                ("reimported.bundle", reimportedJSON),
            ]
            for (surfaceName, text) in surfaces {
                for secret in forbidden {
                    #expect(!text.contains(secret), "Case \(index) \(surfaceName) leaked \(secret)")
                }
            }

            #expect(preview.redactionsApplied.contains("Private paths or sensitive patterns redacted from profile labels"))
            #expect(preview.redactionsApplied.contains("Private paths or sensitive patterns redacted from task metadata"))
            #expect(preview.redactionsApplied.contains("Private paths or sensitive patterns redacted from test metadata"))
            if isFull {
                #expect(preview.redactionsApplied.contains("Unsafe paths or sensitive names removed from trace metadata"))
                #expect(preview.redactionsApplied.contains("Private paths or sensitive patterns redacted from dependency graphs"))
            }

            for run in decoded.runs {
                let labels = try #require(run.report?.testExecutions).map(\.testName)
                for index in privatePaths.indices {
                    #expect(labels.contains("loads\(index) [REDACTED_PATH]"))
                }
                #expect(run.projectLabel == "my-app")
                #expect(run.requestedTasks.contains(":app:compileKotlin"))
                #expect(run.tags.contains("nightly"))
                #expect(run.context.flags.contains("configuration cache"))
                let report = try #require(run.report)
                #expect(report.sourcePath == "")
                #expect(report.tasks.contains(where: { $0.path == ":app:compileKotlin" }))
                #expect(report.testExecutions?.contains(where: {
                    $0.className == "com.example.OrderTest" && $0.testName == "verifiesCheckout"
                }) == true)
                if isFull {
                    #expect(report.trace?.properties == ["internalFlag"])
                    #expect(report.trace?.scripts.map(\.file) == ["app/build.gradle.kts"])
                    #expect(report.trace?.scripts.first?.markers.map(\.name) == ["internalFlag"])
                    #expect(report.dependencyGraphs?.contains(where: { graph in
                        graph.edges.contains(where: { $0.requested == "org.junit:junit:4.13.2" })
                    }) == true)
                }
            }

            for detail in workspace.details {
                #expect(detail.report?.sourcePath == "")
                #expect(detail.record.context.directory == "")
                #expect(detail.record.requestedTasks.contains(":app:compileKotlin"))
                #expect(detail.report?.tasks.contains(where: { $0.path == ":app:compileKotlin" }) == true)
                #expect(detail.report?.testExecutions?.contains(where: {
                    $0.className == "com.example.OrderTest" && $0.testName == "verifiesCheckout"
                }) == true)
            }
        }
    }

    @Test("Redactor preserves safe Gradle labels while redacting local and CI paths")
    func preservesSafeLabelsDuringPortableRedaction() {
        let safeLabels = [
            ":app:compileKotlin",
            ":checkout:test",
            ":core",
            ":feature:cart",
            "com.example.OrderTest",
            "verifiesCheckout",
            "verifiesOrder[0]",
            "com.squareup.okhttp3:okhttp:4.12.0",
            "org.junit:junit:4.13.2",
            "project :core",
            "app/build.gradle.kts",
            "settings.gradle",
            "feature/checkout",
            "shop / lab.Test",
            "Evaluating root project",
            "nightly",
            "main-branch",
            "slow-checkout",
        ]
        for label in safeLabels {
            let result = DiagnosticRedactor.redactForPortableExport(label)
            #expect(result.text == label, "Expected safe label unchanged: \(label)")
            #expect(result.count == 0)
        }
    }

    // MARK: - Fixture helper

    private func makeRichBuildDetail(
        id: UUID,
        projectID: String,
        scanPath: String?,
        profilePath: String?,
        startedAt: Date,
        duration: TimeInterval,
        outcome: BuildOutcome,
        directory: String,
        failure: String?,
        gitBranch: String?,
        gitCommit: String?,
        tasks: [ProfileTask]
    ) -> BuildDetail {
        var context = RunContext(basis: .client)
        context.directory = directory
        context.failure = failure
        context.jdk = "21.0.10"
        context.workers = 8
        context.flags = ["configuration cache"]
        context.schema = ReportContract.clientSchemaVersion
        context.source = .launcher
        context.collectorVersion = ReportContract.collectorVersion

        let record = BuildRecord(
            id: id,
            projectID: projectID,
            startedAt: startedAt,
            duration: duration,
            outcome: outcome,
            requestedTasks: [":app:test"],
            gradleVersion: "9.0.0",
            profilePath: profilePath,
            scanPath: scanPath,
            gitBranch: gitBranch,
            gitCommit: gitCommit,
            context: context
        )

        let fakeHash = Data(repeating: 0xAB, count: 32).base64EncodedString()
        let trace = BuildTrace(
            properties: ["internalFlag"],
            scripts: [
                BuildTrace.Script(
                    file: "app/build.gradle.kts",
                    sha256: fakeHash,
                    markers: [BuildTrace.Marker(kind: "findProperty", name: "internalFlag", line: 12)]
                )
            ]
        )
        let tests = [
            TestAttemptRecord(
                taskPath: ":app:test",
                suiteName: "com.example.AppTest",
                className: "com.example.AppTest",
                testName: "rendersSummary",
                attempt: 1,
                outcome: .passed,
                duration: 0.12
            )
        ]
        let graphs = [
            ResolvedConfigurationGraph(
                configurationPath: ":app:runtimeClasspath",
                edges: [
                    DependencyEdge(
                        from: ":app",
                        requested: "com.internal:billing-engine:1.0.0",
                        selected: "com.internal:billing-engine:1.2.0",
                        conflict: true,
                        selectionReasons: ["Conflict resolution"]
                    )
                ],
                phase: .execution
            )
        ]

        let report = ProfileReport(
            sourcePath: scanPath ?? "",
            startedAt: startedAt,
            requestedTasks: [":app:test"],
            summary: ProfileSummary(
                totalBuildTime: duration,
                startup: 0.2,
                settingsAndBuildSrc: 0.1,
                loadingProjects: 0.1,
                configuringProjects: 0.3,
                artifactTransforms: 0.0,
                taskExecution: max(0, duration - 0.7)
            ),
            configuration: [],
            dependencyResolution: [],
            artifactTransforms: [],
            projectTotals: [],
            tasks: tasks,
            declaredOutcome: outcome,
            trace: trace,
            testExecutions: tests,
            dependencyGraphs: graphs
        )

        return BuildDetail(record: record, report: report)
    }
}
