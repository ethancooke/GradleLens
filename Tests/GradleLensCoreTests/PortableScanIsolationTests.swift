import Foundation
import Testing
@testable import GradleLensCore

struct PortableScanIsolationTests {
    private let importer = PortableScanImporter()

    private func makeSummary(total: TimeInterval = 5.0) -> ProfileSummary {
        ProfileSummary(
            totalBuildTime: total,
            startup: 0.4,
            settingsAndBuildSrc: 0.5,
            loadingProjects: 0.3,
            configuringProjects: 0.8,
            artifactTransforms: 0.2,
            taskExecution: max(0, total - 2.2)
        )
    }

    private func makeReport(
        sourcePath: String = "/Users/teammate/secret-repo/build.json",
        tasks: [ProfileTask]? = nil,
        trace: BuildTrace? = nil,
        tests: [TestAttemptRecord]? = nil,
        graphs: [ResolvedConfigurationGraph]? = nil
    ) -> ProfileReport {
        ProfileReport(
            sourcePath: sourcePath,
            startedAt: Date(timeIntervalSince1970: 1_700_000_000),
            requestedTasks: [":app:assembleDebug"],
            summary: makeSummary(),
            configuration: [],
            dependencyResolution: [],
            artifactTransforms: [],
            projectTotals: [],
            tasks: tasks ?? [
                ProfileTask(path: ":app:compileKotlin", duration: 2.0, result: .fromCache),
                ProfileTask(path: ":app:assembleDebug", duration: 0.8, result: .executed),
            ],
            declaredOutcome: .succeeded,
            generator: "gradlelens-collector",
            trace: trace,
            testExecutions: tests,
            dependencyGraphs: graphs
        )
    }

    private func makeRun(
        id: UUID = UUID(),
        projectLabel: String = "checkout-app",
        startedAt: Date = Date(timeIntervalSince1970: 1_700_000_000),
        duration: TimeInterval = 5.0,
        outcome: BuildOutcome = .succeeded,
        requestedTasks: [String] = [":app:assembleDebug"],
        directory: String = "",
        flags: [String] = [],
        report: ProfileReport? = nil,
        tags: [String] = ["shared"],
        trigger: String? = "cli"
    ) -> PortableScanRun {
        var context = RunContext(basis: .client)
        context.directory = directory
        context.flags = flags
        return PortableScanRun(
            id: id,
            projectLabel: projectLabel,
            startedAt: startedAt,
            duration: duration,
            outcome: outcome,
            requestedTasks: requestedTasks,
            gradleVersion: "8.10",
            gitBranch: "main",
            gitCommit: "abcdef1234567890",
            context: context,
            report: report ?? makeReport(),
            tags: tags,
            trigger: trigger
        )
    }

    private func encode(_ bundle: PortableScanBundle, iso8601: Bool = false) throws -> Data {
        let encoder = JSONEncoder()
        if iso8601 {
            encoder.dateEncodingStrategy = .iso8601
        }
        return try encoder.encode(bundle)
    }

    @Test("Imports valid single-run and comparison bundles in isolation")
    func importsValidBundles() throws {
        let singleBundle = PortableScanBundle(
            kind: .singleRun,
            runs: [makeRun(directory: "apps/mobile")]
        )
        let singleWorkspace = try importer.importData(encode(singleBundle))

        #expect(singleWorkspace.isImportedSharedScan == true)
        #expect(singleWorkspace.isExcludedFromLocalBaselines == true)
        #expect(singleWorkspace.isolatedProjectID == "imported://\(singleBundle.bundleID.uuidString.lowercased())")
        #expect(singleWorkspace.details.count == 1)
        #expect(singleWorkspace.comparison == nil)

        let singleDetail = singleWorkspace.details[0]
        #expect(singleDetail.record.projectID == singleWorkspace.isolatedProjectID)
        #expect(singleDetail.record.scanPath == nil)
        #expect(singleDetail.record.profilePath == nil)
        #expect(singleDetail.record.context.directory == "")
        #expect(singleDetail.record.context.flags.contains("imported scan"))
        #expect(singleDetail.report?.sourcePath == "")

        let baselineRun = makeRun(
            id: UUID(),
            startedAt: Date(timeIntervalSince1970: 1_700_000_000),
            duration: 5.0,
            report: makeReport(tasks: [
                ProfileTask(path: ":app:compileKotlin", duration: 0.4, result: .fromCache),
                ProfileTask(path: ":app:assembleDebug", duration: 0.8, result: .executed),
            ])
        )
        let candidateRun = makeRun(
            id: UUID(),
            startedAt: Date(timeIntervalSince1970: 1_700_000_120),
            duration: 8.5,
            report: makeReport(tasks: [
                ProfileTask(
                    path: ":app:compileKotlin",
                    duration: 3.9,
                    result: .executed,
                    reasons: ["Input property changed"],
                    changedInputs: ["compilerArgs"]
                ),
                ProfileTask(path: ":app:assembleDebug", duration: 0.8, result: .executed),
            ])
        )
        let comparisonBundle = PortableScanBundle(
            kind: .comparison,
            runs: [baselineRun, candidateRun]
        )
        let comparisonWorkspace = try importer.importData(encode(comparisonBundle, iso8601: true))

        #expect(comparisonWorkspace.isImportedSharedScan == true)
        #expect(comparisonWorkspace.details.count == 2)
        let comparison = try #require(comparisonWorkspace.comparison)
        #expect(comparison.canCompareDuration == true)
        #expect(abs(comparison.durationDelta - 3.5) < 0.001)
        #expect(comparison.hasTaskEvidence == true)
        #expect(comparison.cacheFlips.count == 1)
        let flip = comparison.cacheFlips[0]
        #expect(flip.path == ":app:compileKotlin")
        let explanation = try #require(flip.reuseExplanation)
        #expect(explanation.isReuseLoss == true)
        #expect(explanation.changedInputs == ["compilerArgs"])
    }

    @Test("Imported runs never enter local baselines, overviews, or trend cohorts")
    func isolatesFromLocalBaselines() throws {
        let localProjectID = "/Users/dev/local-checkout"
        let baseDate = Date(timeIntervalSince1970: 1_700_100_000)

        var localHistory: [BuildRecord] = []
        for index in 0..<6 {
            let record = BuildRecord(
                id: UUID(),
                projectID: localProjectID,
                startedAt: baseDate.addingTimeInterval(Double(index * 60)),
                duration: 4.0 + Double(index % 2) * 0.2,
                outcome: .succeeded,
                requestedTasks: [":app:assembleDebug"],
                gradleVersion: "8.10",
                gitBranch: "main",
                context: RunContext(basis: .client)
            )
            localHistory.append(record)
        }
        let targetLocal = BuildRecord(
            id: UUID(),
            projectID: localProjectID,
            startedAt: baseDate.addingTimeInterval(1_200),
            duration: 9.0,
            outcome: .succeeded,
            requestedTasks: [":app:assembleDebug"],
            gradleVersion: "8.10",
            gitBranch: "main",
            context: RunContext(basis: .client)
        )

        let importedRun = makeRun(
            startedAt: baseDate.addingTimeInterval(1_100),
            duration: 100.0
        )
        let workspace = try importer.importData(encode(PortableScanBundle(kind: .singleRun, runs: [importedRun])))
        let importedRecord = workspace.details[0].record

        let mixed = localHistory + [importedRecord, targetLocal]

        let insights = try #require(
            BuildInsights.analyze(BuildDetail(record: targetLocal, report: nil), history: mixed) { row in
                BuildDetail(record: row, report: nil)
            }
        )
        #expect(insights.baseline.count == localHistory.count)
        #expect(insights.baseline.allSatisfy { $0.projectID == localProjectID })
        #expect(!insights.baseline.contains(where: { $0.id == importedRecord.id }))
        #expect(insights.settingsReference?.id != importedRecord.id)

        let previous = targetLocal.previous(in: mixed)
        #expect(previous?.id == localHistory.last?.id)
        #expect(previous?.id != importedRecord.id)
        #expect(targetLocal.differences(from: importedRecord).contains("project or working directory"))

        let overview = ProjectOverview(
            history: mixed,
            projectID: localProjectID,
            command: nil,
            range: TrendRange(preset: .all),
            now: baseDate.addingTimeInterval(2_000)
        )
        #expect(!overview.runs.contains(where: { $0.id == importedRecord.id }))
        #expect(!overview.matched.contains(where: { $0.id == importedRecord.id }))
        #expect(overview.runs.allSatisfy { $0.projectID == localProjectID })

        let cohortWithLocalLatest = TrendAnalyzer().cohort(mixed)
        #expect(!cohortWithLocalLatest.contains(where: { $0.id == importedRecord.id }))
        #expect(cohortWithLocalLatest.count == localHistory.count + 1)

        let newerImported = makeRun(
            startedAt: baseDate.addingTimeInterval(1_800),
            duration: 50.0
        )
        let newerWorkspace = try importer.importData(encode(PortableScanBundle(kind: .singleRun, runs: [newerImported])))
        let newerImportedRecord = newerWorkspace.details[0].record
        let filteredForLocal = ImportedScanWorkspace.excludeImported(from: mixed + [newerImportedRecord])
        #expect(!filteredForLocal.contains(where: { ImportedScanWorkspace.isImported($0) }))
        let filteredCohort = TrendAnalyzer().cohort(filteredForLocal)
        #expect(filteredCohort.allSatisfy { $0.projectID == localProjectID })
        #expect(filteredCohort.count == localHistory.count + 1)
    }

    @Test("Validates schema version, size limits, malformed JSON, run invariants, and unsafe content")
    func validatesVersionSizeAndInvariants() throws {
        let unsupportedJSON = Data("""
        {"schemaVersion": 99, "bundleID": "\(UUID().uuidString)", "kind": "singleRun", "runs": []}
        """.utf8)
        #expect(throws: ImportedScanError.unsupportedSchemaVersion(99)) {
            _ = try importer.importData(unsupportedJSON)
        }

        let oversized = Data(repeating: 0x20, count: PortableScanBundle.maxByteSize + 1)
        #expect(throws: ImportedScanError.exceedsSizeLimit(
            bytes: PortableScanBundle.maxByteSize + 1,
            limit: PortableScanBundle.maxByteSize
        )) {
            _ = try importer.importData(oversized)
        }

        do {
            _ = try importer.importData(Data("{not valid json".utf8))
            Issue.record("Expected malformedBundle error")
        } catch let error as ImportedScanError {
            guard case .malformedBundle = error else {
                Issue.record("Expected malformedBundle, got \(error)")
                return
            }
        }

        let badComparisonCount = PortableScanBundle(kind: .comparison, runs: [makeRun()])
        do {
            _ = try importer.importData(encode(badComparisonCount))
            Issue.record("Expected invalidRunData for comparison with 1 run")
        } catch let error as ImportedScanError {
            guard case .invalidRunData = error else {
                Issue.record("Expected invalidRunData, got \(error)")
                return
            }
        }

        let duplicateID = UUID()
        let duplicateRunBundle = PortableScanBundle(
            kind: .comparison,
            runs: [makeRun(id: duplicateID), makeRun(id: duplicateID)]
        )
        do {
            _ = try importer.importData(encode(duplicateRunBundle))
            Issue.record("Expected invalidRunData for duplicate run IDs")
        } catch let error as ImportedScanError {
            guard case .invalidRunData = error else {
                Issue.record("Expected invalidRunData, got \(error)")
                return
            }
        }

        let negativeDuration = PortableScanBundle(
            kind: .singleRun,
            runs: [makeRun(duration: -1.5)]
        )
        do {
            _ = try importer.importData(encode(negativeDuration))
            Issue.record("Expected invalidRunData for negative duration")
        } catch let error as ImportedScanError {
            guard case .invalidRunData = error else {
                Issue.record("Expected invalidRunData, got \(error)")
                return
            }
        }

        let duplicateTasks = PortableScanBundle(
            kind: .singleRun,
            runs: [makeRun(report: makeReport(tasks: [
                ProfileTask(path: ":app:compile", duration: 1.0, result: .executed),
                ProfileTask(path: ":app:compile", duration: 2.0, result: .executed),
            ]))]
        )
        do {
            _ = try importer.importData(encode(duplicateTasks))
            Issue.record("Expected invalidRunData for duplicate task paths")
        } catch let error as ImportedScanError {
            guard case .invalidRunData = error else {
                Issue.record("Expected invalidRunData, got \(error)")
                return
            }
        }

        let traversalLabel = PortableScanBundle(
            kind: .singleRun,
            runs: [makeRun(projectLabel: "../../etc")]
        )
        do {
            _ = try importer.importData(encode(traversalLabel))
            Issue.record("Expected unsafeContent for path-traversal projectLabel")
        } catch let error as ImportedScanError {
            guard case .unsafeContent = error else {
                Issue.record("Expected unsafeContent, got \(error)")
                return
            }
        }

        let traversalDirectory = PortableScanBundle(
            kind: .singleRun,
            runs: [makeRun(directory: "../outside")]
        )
        do {
            _ = try importer.importData(encode(traversalDirectory))
            Issue.record("Expected unsafeContent for path-traversal directory")
        } catch let error as ImportedScanError {
            guard case .unsafeContent = error else {
                Issue.record("Expected unsafeContent, got \(error)")
                return
            }
        }
    }

    @Test("Does not read referenced local files and strips local paths from imported details")
    func performsZeroLocalFileAccess() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gradlelens-import-zero-io-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let realFile = tempDir.appendingPathComponent("build.gradle.kts")
        try Data("println(\"must not be read or executed\")".utf8).write(to: realFile)
        let missingFilePath = tempDir.appendingPathComponent("does-not-exist/build.json").path

        let traceJSON = Data("""
        {
          "properties": ["envName"],
          "scripts": [
            {
              "file": "app/build.gradle.kts",
              "sha256": "\(Data(repeating: 0xAA, count: 32).base64EncodedString())",
              "markers": [
                { "kind": "gradleProperty", "name": "envName", "line": 1 }
              ]
            }
          ]
        }
        """.utf8)
        let decodedTrace = try JSONDecoder().decode(BuildTrace.self, from: traceJSON)

        let bundle = PortableScanBundle(
            kind: .singleRun,
            runs: [
                makeRun(
                    report: makeReport(
                        sourcePath: realFile.path,
                        trace: decodedTrace
                    )
                )
            ]
        )
        let workspace = try importer.importData(encode(bundle))
        let detail = workspace.details[0]
        #expect(detail.record.scanPath == nil)
        #expect(detail.record.profilePath == nil)
        #expect(detail.report?.sourcePath == "")
        #expect(detail.record.context.directory == "")
        #expect(detail.report?.trace?.scripts.first?.file == "app/build.gradle.kts")

        let missingBundle = PortableScanBundle(
            kind: .singleRun,
            runs: [makeRun(report: makeReport(sourcePath: missingFilePath))]
        )
        let missingWorkspace = try importer.importData(encode(missingBundle))
        #expect(missingWorkspace.details[0].report?.sourcePath == "")
        #expect(missingWorkspace.details[0].record.scanPath == nil)
        #expect(missingWorkspace.details[0].record.profilePath == nil)
    }

    @Test("importFile rejects symlinks and oversized files before loading bytes")
    func importFileRejectsSymlinksAndOversizedFiles() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gradlelens-import-file-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let validFile = tempDir.appendingPathComponent("scan.json")
        let validBundle = PortableScanBundle(kind: .singleRun, runs: [makeRun()])
        try encode(validBundle).write(to: validFile)

        let imported = try importer.importFile(at: validFile)
        #expect(imported.id == validBundle.bundleID)

        let symlinkURL = tempDir.appendingPathComponent("link.json")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: validFile)
        do {
            _ = try importer.importFile(at: symlinkURL)
            Issue.record("Expected unsafeContent for symlink")
        } catch let error as ImportedScanError {
            guard case .unsafeContent = error else {
                Issue.record("Expected unsafeContent, got \(error)")
                return
            }
        }

        let oversizedFile = tempDir.appendingPathComponent("oversized.json")
        let oversizedBytes = PortableScanBundle.maxByteSize + 1024
        FileManager.default.createFile(atPath: oversizedFile.path, contents: nil)
        let handle = try FileHandle(forWritingTo: oversizedFile)
        try handle.truncate(atOffset: UInt64(oversizedBytes))
        try handle.close()

        #expect(throws: ImportedScanError.exceedsSizeLimit(
            bytes: oversizedBytes,
            limit: PortableScanBundle.maxByteSize
        )) {
            _ = try importer.importFile(at: oversizedFile)
        }
    }

    @Test("Sanitizes nested paths and credentials inside crafted external bundles on import")
    func sanitizesCraftedBundleOnImport() throws {
        let fakeHash = Data(repeating: 0xEF, count: 32).base64EncodedString()
        let unsafeTraceJSON = Data("""
        {
          "properties": ["envName", "api_key=supersecret123"],
          "scripts": [
            {
              "file": "/Users/alice/dev/secret-checkout/build.gradle.kts",
              "sha256": "\(fakeHash)",
              "markers": [
                { "kind": "findProperty", "name": "envName", "line": 1 }
              ]
            },
            {
              "file": "app/build.gradle.kts",
              "sha256": "\(fakeHash)",
              "markers": [
                { "kind": "findProperty", "name": "envName", "line": 4 },
                { "kind": "dependsOn", "name": "/home/bob/work/private-app", "line": 6 }
              ]
            }
          ]
        }
        """.utf8)
        let unsafeTrace = try JSONDecoder().decode(BuildTrace.self, from: unsafeTraceJSON)

        let report = ProfileReport(
            sourcePath: "/Users/alice/dev/secret-checkout/build.json",
            startedAt: Date(timeIntervalSince1970: 1_700_000_000),
            requestedTasks: [":app:compileKotlin", "file:///Users/alice/dev/secret-checkout/foo"],
            summary: makeSummary(),
            configuration: [NamedDuration(name: "/Users/alice/dev/secret-checkout", duration: 0.2)],
            dependencyResolution: [NamedDuration(name: "https://deploy:s3cr3t@repo.internal/maven", duration: 0.1)],
            artifactTransforms: [NamedDuration(name: "C:\\Users\\alice\\secret-checkout", duration: 0.1)],
            projectTotals: [NamedDuration(name: ":app", duration: 1.0)],
            tasks: [
                ProfileTask(
                    path: ":app:compileKotlin",
                    duration: 1.0,
                    result: .executed,
                    reasons: ["changed /Users/alice/dev/secret-checkout/Main.kt"],
                    changedInputs: ["ghp_SecretToken1234567890"],
                    cacheEligibilityReason: "Authorization: Bearer tok_secret999"
                ),
            ],
            declaredOutcome: .succeeded,
            generator: "collector /home/bob/work/private-app",
            trace: unsafeTrace,
            testExecutions: [
                TestAttemptRecord(
                    taskPath: ":app:test",
                    suiteName: "com.example.OrderTest",
                    className: "com.example.OrderTest",
                    testName: "reads /Users/alice/dev/secret-checkout/order.json",
                    attempt: 1,
                    outcome: .passed,
                    duration: 0.1
                ),
            ],
            dependencyGraphs: [
                ResolvedConfigurationGraph(
                    configurationPath: ":app:runtimeClasspath",
                    edges: [
                        DependencyEdge(
                            from: ":app",
                            requested: "org.junit:junit:4.13.2",
                            selected: "org.junit:junit:4.13.2",
                            selectionReasons: ["from /Users/alice/dev/secret-checkout"]
                        ),
                    ]
                ),
            ]
        )

        let bundle = PortableScanBundle(
            kind: .singleRun,
            runs: [
                makeRun(
                    requestedTasks: [":app:compileKotlin"],
                    flags: ["api_key=supersecret123"],
                    report: report,
                    tags: ["nightly", "path=/Users/alice/dev/secret-checkout"],
                    trigger: "ghp_SecretToken1234567890"
                ),
            ]
        )

        let workspace = try importer.importData(encode(bundle))
        let sanitizedJSON = String(decoding: try PortableScanExporter.makeEncoder().encode(workspace.bundle), as: UTF8.self)
        for secret in [
            "/Users/alice",
            "/home/bob",
            "secret-checkout",
            "private-app",
            "file://",
            "C:\\Users",
            "ghp_SecretToken1234567890",
            "deploy:s3cr3t",
            "repo.internal",
            "supersecret123",
            "tok_secret999",
        ] {
            #expect(!sanitizedJSON.contains(secret), "Imported workspace leaked \(secret)")
        }

        let detail = workspace.details[0]
        #expect(detail.record.context.directory == "")
        #expect(detail.report?.sourcePath == "")
        #expect(detail.report?.tasks.first?.path == ":app:compileKotlin")
        #expect(detail.report?.testExecutions?.first?.className == "com.example.OrderTest")
        #expect(detail.report?.trace?.properties == ["envName"])
        #expect(detail.report?.trace?.scripts.map(\.file) == ["app/build.gradle.kts"])
        #expect(detail.report?.trace?.scripts.first?.markers.map(\.name) == ["envName"])
        #expect(detail.report?.dependencyGraphs?.first?.edges.first?.requested == "org.junit:junit:4.13.2")
        #expect(workspace.bundle.runs[0].tags.contains("nightly"))
    }

    @Test("Rejects control characters inside nested profile, trace, and dependency graph fields")
    func rejectsControlCharactersInNestedFields() throws {
        let controlProfileReport = ProfileReport(
            sourcePath: "",
            startedAt: Date(timeIntervalSince1970: 1_700_000_000),
            requestedTasks: [":app:test"],
            summary: makeSummary(),
            configuration: [NamedDuration(name: "bad\u{0000}label", duration: 0.1)],
            dependencyResolution: [],
            artifactTransforms: [],
            projectTotals: [],
            tasks: []
        )
        do {
            _ = try importer.importData(encode(PortableScanBundle(kind: .singleRun, runs: [makeRun(report: controlProfileReport)])))
            Issue.record("Expected unsafeContent for control character in profile entry")
        } catch let error as ImportedScanError {
            guard case .unsafeContent = error else {
                Issue.record("Expected unsafeContent, got \(error)")
                return
            }
        }

        let controlEdgeReport = makeReport(graphs: [
            ResolvedConfigurationGraph(
                configurationPath: ":app:runtimeClasspath",
                edges: [
                    DependencyEdge(
                        from: ":app",
                        requested: "org.junit:junit:4.13.2",
                        selected: "org.junit:junit:4.13.2",
                        selectionReasons: ["reason\u{0007}bad"]
                    ),
                ]
            ),
        ])
        do {
            _ = try importer.importData(encode(PortableScanBundle(kind: .singleRun, runs: [makeRun(report: controlEdgeReport)])))
            Issue.record("Expected unsafeContent for control character in dependency edge")
        } catch let error as ImportedScanError {
            guard case .unsafeContent = error else {
                Issue.record("Expected unsafeContent, got \(error)")
                return
            }
        }
    }
}
