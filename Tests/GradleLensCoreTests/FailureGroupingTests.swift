import Foundation
import Testing
@testable import GradleLensCore

@Suite("Failure classification and grouping")
struct FailureGroupingTests {
    private let baseDate = Date(timeIntervalSince1970: 1_735_000_000)

    private func makeDetail(
        id: UUID = UUID(),
        projectID: String = "proj-1",
        offset: TimeInterval = 0,
        outcome: BuildOutcome = .failed,
        tasks: [String] = [":app:assembleDebug"],
        branch: String? = "main",
        basis: TimingBasis = .client,
        partial: Bool = false,
        flags: [String] = [],
        failure: String? = nil,
        scriptFailed: Bool? = nil,
        failedTasks: [String] = [],
        reportTasks: [ProfileTask] = [],
        testExecutions: [TestAttemptRecord]? = nil
    ) -> BuildDetail {
        var context = RunContext(basis: basis)
        context.directory = "/Users/dev/project"
        context.failure = failure
        context.scriptFailed = scriptFailed
        context.failedTasks = failedTasks
        context.partial = partial
        context.flags = flags
        let record = BuildRecord(
            id: id,
            projectID: projectID,
            startedAt: baseDate.addingTimeInterval(offset),
            duration: 5.0,
            outcome: outcome,
            requestedTasks: tasks,
            gradleVersion: "9.0",
            gitBranch: branch,
            context: context
        )
        let report: ProfileReport? = (reportTasks.isEmpty && testExecutions == nil) ? nil : ProfileReport(
            sourcePath: "/Users/dev/project/profile.html",
            startedAt: record.startedAt,
            requestedTasks: tasks,
            summary: ProfileSummary(
                totalBuildTime: 5,
                startup: 0.5,
                settingsAndBuildSrc: 0.2,
                loadingProjects: 0.3,
                configuringProjects: 1.0,
                artifactTransforms: 0,
                taskExecution: 3.0
            ),
            configuration: [],
            dependencyResolution: [],
            artifactTransforms: [],
            projectTotals: [],
            tasks: reportTasks,
            declaredOutcome: outcome,
            testExecutions: testExecutions
        )
        return BuildDetail(record: record, report: report)
    }

    @Test func classifiesCompilationFailures() {
        let kotlinDetail = makeDetail(failedTasks: [":app:compileKotlin", ":core:compileTestKotlin"])
        let kotlinSigs = FailureClassifier.classify(detail: kotlinDetail)
        #expect(kotlinSigs.count == 2)
        #expect(kotlinSigs.allSatisfy { $0.category == .compilation })
        #expect(kotlinSigs[0].title == ":app:compileKotlin · Compilation failure")
        #expect(kotlinSigs[1].title == ":core:compileTestKotlin · Compilation failure")

        let exceptionDetail = makeDetail(failure: "CompilationFailedException")
        let exceptionSigs = FailureClassifier.classify(detail: exceptionDetail)
        #expect(exceptionSigs.count == 1)
        #expect(exceptionSigs[0].category == .compilation)
        #expect(exceptionSigs[0].exceptionClass == "CompilationFailedException")
    }

    @Test func classifiesConfigurationFailures() throws {
        let location = try #require(SourceLocation(relativePath: "build.gradle.kts", line: 18))
        let scriptDetail = makeDetail(scriptFailed: true)
        let scriptSigs = FailureClassifier.classify(detail: scriptDetail, sourceLocation: location)
        #expect(scriptSigs.count == 1)
        #expect(scriptSigs[0].category == .configuration)
        #expect(scriptSigs[0].title == "build.gradle.kts · Configuration failure")
        #expect(scriptSigs[0].location == location)

        let configExcDetail = makeDetail(failure: "org.gradle.api.ProjectConfigurationException")
        let configExcSigs = FailureClassifier.classify(detail: configExcDetail)
        #expect(configExcSigs.count == 1)
        #expect(configExcSigs[0].category == .configuration)
        #expect(configExcSigs[0].exceptionClass == "ProjectConfigurationException")

        // When failedTasks is non-empty and scriptFailed is not true, it is not a configuration failure.
        let taskWithConfigExc = makeDetail(failure: "InvalidUserCodeException", failedTasks: [":app:detekt"])
        let taskSigs = FailureClassifier.classify(detail: taskWithConfigExc)
        #expect(taskSigs.count == 1)
        #expect(taskSigs[0].category == .executionOther)
    }

    @Test func classifiesTaskSelectionFailures() {
        for exceptionName in ["TaskSelectionException", "UnknownTaskException"] {
            let detail = makeDetail(failure: exceptionName)
            let sigs = FailureClassifier.classify(detail: detail)
            #expect(sigs.count == 1)
            #expect(sigs[0].category == .taskSelection)
            #expect(sigs[0].exceptionClass == exceptionName)
            #expect(sigs[0].title == "\(exceptionName) · Task selection")
        }
    }

    @Test func classifiesTestFailuresFromLiveExecutionsAndTaskFallback() {
        let liveExecutions = [
            // Confirmed retry pass (attempt 1 failed, attempt 2 passed with positive retry evidence) -> must NOT be reported.
            TestAttemptRecord(
                taskPath: ":app:test",
                suiteName: "lab.RetryTest",
                className: "lab.RetryTest",
                testName: "flaky",
                attempt: 1,
                outcome: .failed,
                duration: 0.1
            ),
            TestAttemptRecord(
                taskPath: ":app:test",
                suiteName: "lab.RetryTest",
                className: "lab.RetryTest",
                testName: "flaky",
                attempt: 2,
                outcome: .passed,
                duration: 0.1,
                retryEvidence: .confirmed
            ),
            // Persistent failure -> must be reported once.
            TestAttemptRecord(
                taskPath: ":app:test",
                suiteName: "lab.OrderTest",
                className: "lab.OrderTest",
                testName: "verifiesOrder",
                attempt: 1,
                outcome: .failed,
                duration: 0.2
            ),
            TestAttemptRecord(
                taskPath: ":app:test",
                suiteName: "lab.OrderTest",
                className: "lab.OrderTest",
                testName: "verifiesOrder",
                attempt: 2,
                outcome: .failed,
                duration: 0.2
            ),
        ]
        // Include a second test task with no live records to test task-only fallback.
        let detail = makeDetail(
            failedTasks: [":app:test", ":lib:testDebugUnitTest"],
            testExecutions: liveExecutions
        )
        let sigs = FailureClassifier.classify(detail: detail)
        #expect(sigs.count == 2)
        #expect(sigs.allSatisfy { $0.category == .testFailure })
        #expect(sigs[0].testCaseKey == ":app:test#lab.OrderTest#lab.OrderTest#verifiesOrder")
        #expect(sigs[0].title == ":app:test · OrderTest.verifiesOrder")
        #expect(sigs[1].taskPath == ":lib:testDebugUnitTest")
        #expect(sigs[1].testCaseKey == nil)
        #expect(sigs[1].title == ":lib:testDebugUnitTest · Test failure")
    }

    @Test func classifiesDependencyResolutionAndUnknownFailures() {
        for name in [
            "ResolveException",
            "ModuleVersionNotFoundException",
            "ArtifactResolveException",
            "DependencyVerificationException",
        ] {
            let sigs = FailureClassifier.classify(detail: makeDetail(failure: name))
            #expect(sigs.count == 1)
            #expect(sigs[0].category == .dependencyResolution)
            #expect(sigs[0].exceptionClass == name)
        }

        // Unrecognized raw message must never leak into signature metadata or fingerprint.
        let unknown = makeDetail(failure: "CustomSecretException: api_key=SUPER_SECRET_VALUE")
        let sigs = FailureClassifier.classify(detail: unknown)
        #expect(sigs.count == 1)
        #expect(sigs[0].category == .unknown)
        #expect(sigs[0].exceptionClass == nil)
        #expect(!sigs[0].fingerprint.contains("SUPER_SECRET_VALUE"))
        #expect(!sigs[0].title.contains("SUPER_SECRET_VALUE"))
    }

    @Test func groupsRecurringFailuresAndMatchesLastSuccess() throws {
        let matchingSuccess = makeDetail(offset: 0, outcome: .succeeded, tasks: [":app:test"], branch: "main")
        let wrongCommandSuccess = makeDetail(offset: 600, outcome: .succeeded, tasks: [":lib:check"], branch: "main")
        let wrongBranchSuccess = makeDetail(offset: 1200, outcome: .succeeded, tasks: [":app:test"], branch: "feature")
        let partialSuccess = makeDetail(offset: 1500, outcome: .succeeded, tasks: [":app:test"], branch: "main", partial: true)
        let firstFail = makeDetail(offset: 1800, outcome: .failed, tasks: [":app:test"], branch: "main", failedTasks: [":app:compileKotlin"])
        let secondFail = makeDetail(offset: 7200, outcome: .failed, tasks: [":app:test"], branch: "main", failedTasks: [":app:compileKotlin"])
        let laterSuccess = makeDetail(offset: 9000, outcome: .succeeded, tasks: [":app:test"], branch: "main")

        let groups = FailureGrouper.group(details: [
            matchingSuccess,
            wrongCommandSuccess,
            wrongBranchSuccess,
            partialSuccess,
            firstFail,
            secondFail,
            laterSuccess,
        ])

        #expect(groups.count == 1)
        let group = try #require(groups.first)
        #expect(group.signature.category == .compilation)
        #expect(group.occurrenceCount == 2)
        #expect(group.firstSeen == firstFail.record.startedAt)
        #expect(group.lastSeen == secondFail.record.startedAt)
        #expect(group.firstSeenRunID == firstFail.record.id)
        #expect(group.latestRunID == secondFail.record.id)
        #expect(group.runIDs == [secondFail.record.id, firstFail.record.id])
        #expect(group.lastMatchingSuccess?.id == matchingSuccess.record.id)
        #expect(group.comparisonNote == "Last matching success was 2 hours earlier (same command and recorded settings).")
    }

    @Test func extractsSafeProjectRelativeLocationsAndRejectsUnsafePaths() {
        let root = "/Users/dev/my-project"

        let kotlin = FailureClassifier.extractSafeLocation(
            from: "e: file:///Users/dev/my-project/app/src/Main.kt:42:10 Unresolved reference: secretToken",
            projectRoot: root
        )
        #expect(kotlin?.relativePath == "app/src/Main.kt")
        #expect(kotlin?.line == 42)
        #expect(kotlin?.column == 10)
        #expect(kotlin?.displayText == "app/src/Main.kt:42:10")
        #expect(!String(describing: kotlin).contains("secretToken"))
        #expect(!String(describing: kotlin).contains("/Users/dev"))

        let kotlinParen = FailureClassifier.extractSafeLocation(
            from: "e: /Users/dev/my-project/src/Helper.kt: (12, 4): Type mismatch: password",
            projectRoot: root
        )
        #expect(kotlinParen?.relativePath == "src/Helper.kt")
        #expect(kotlinParen?.line == 12)
        #expect(kotlinParen?.column == 4)

        let java = FailureClassifier.extractSafeLocation(
            from: "/Users/dev/my-project/lib/src/App.java:17: error: cannot find symbol SECRET_KEY",
            projectRoot: root
        )
        #expect(java?.relativePath == "lib/src/App.java")
        #expect(java?.line == 17)
        #expect(java?.column == nil)
        #expect(!String(describing: java).contains("SECRET_KEY"))

        let gradleScript = FailureClassifier.extractSafeLocation(
            from: "Build file '/Users/dev/my-project/build.gradle.kts' line: 18",
            projectRoot: root
        )
        #expect(gradleScript?.relativePath == "build.gradle.kts")
        #expect(gradleScript?.line == 18)

        let rejectedLines = [
            "e: file:///etc/passwd:1:1 denied",
            "e: file:///other/repo/Foo.kt:10:2 outside project",
            "e: file:///Users/dev/my-project-evil/Foo.kt:10:2 prefix collision",
            "e: file:///Users/dev/my-project/src/../../etc/passwd:1:1 traversal",
            "e: file:///Users/dev/my-project/src/../src/Main.kt:10:1 dotdot segment",
            "e: file:///Users/dev/my-project/.env:3:1 sensitive file",
            "e: file:///Users/dev/my-project/signing.keystore:1:1 sensitive ext",
            "e: file:///Users/dev/my-project/config/credentials.json:4:2 sensitive name",
            "e: file:///Users/dev/my-project/local.properties:9:1 sensitive local props",
            "e: file:///Users/dev/my-project/secrets.yaml:2:1 sensitive yaml",
        ]
        for line in rejectedLines {
            #expect(
                FailureClassifier.extractSafeLocation(from: line, projectRoot: root) == nil,
                "Expected rejection for: \(line)"
            )
        }
    }

    @Test func succeededOnlyHistoryProducesEmptyGroups() {
        let details = [
            makeDetail(offset: 0, outcome: .succeeded),
            makeDetail(offset: 60, outcome: .succeeded),
            makeDetail(offset: 120, outcome: .unknown),
        ]
        #expect(FailureClassifier.classify(detail: details[0]).isEmpty)
        #expect(FailureClassifier.classify(detail: details[2]).isEmpty)
        #expect(FailureGrouper.group(details: details).isEmpty)
    }
}
