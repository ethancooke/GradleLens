import Foundation
import Testing
@testable import GradleLensCore

@Suite("Test explorer and history")
struct TestExplorerAndHistoryTests {
    private let baseDate = Date(timeIntervalSince1970: 1_760_000_000)

    private func makeDetail(
        id: UUID = UUID(),
        offsetSeconds: TimeInterval,
        outcome: BuildOutcome = .succeeded,
        testExecutions: [TestAttemptRecord]?
    ) -> BuildDetail {
        let startedAt = baseDate.addingTimeInterval(offsetSeconds)
        let record = BuildRecord(
            id: id,
            projectID: "sample",
            startedAt: startedAt,
            duration: 10,
            outcome: outcome,
            requestedTasks: ["test"]
        )
        let report = ProfileReport(
            sourcePath: "/tmp/\(id.uuidString).json",
            startedAt: startedAt,
            requestedTasks: ["test"],
            summary: ProfileSummary(
                totalBuildTime: 10,
                startup: 0,
                settingsAndBuildSrc: 0,
                loadingProjects: 0,
                configuringProjects: 0,
                artifactTransforms: 0,
                taskExecution: 10
            ),
            configuration: [],
            dependencyResolution: [],
            artifactTransforms: [],
            projectTotals: [],
            tasks: [],
            declaredOutcome: outcome,
            testExecutions: testExecutions
        )
        return BuildDetail(record: record, report: report)
    }

    @Test func failedRunOpensDirectlyAtFailuresWhilePassingRunOpensAll() {
        let failedAttempts = [
            TestAttemptRecord(
                taskPath: ":checkout:test",
                suiteName: "checkout.OrderTest",
                className: "checkout.OrderTest",
                testName: "passesQuickly",
                outcome: .passed,
                duration: 0.05
            ),
            TestAttemptRecord(
                taskPath: ":checkout:test",
                suiteName: "checkout.OrderTest",
                className: "checkout.OrderTest",
                testName: "breaksOnTax",
                attempt: 1,
                outcome: .failed,
                duration: 0.30,
                failureCount: 1
            ),
            TestAttemptRecord(
                taskPath: ":checkout:test",
                suiteName: "checkout.OrderTest",
                className: "checkout.OrderTest",
                testName: "retriesOnce",
                attempt: 1,
                outcome: .failed,
                duration: 0.20,
                failureCount: 1
            ),
            TestAttemptRecord(
                taskPath: ":checkout:test",
                suiteName: "checkout.OrderTest",
                className: "checkout.OrderTest",
                testName: "retriesOnce",
                attempt: 2,
                outcome: .passed,
                duration: 0.15,
                retryEvidence: .confirmed
            )
        ]

        let failedState = TestExplorerState(attempts: failedAttempts)
        let initialFailed = TestExplorerState.initialFilter(for: failedState.cases)
        #expect(initialFailed.outcome == .failed)
        #expect(initialFailed.sortOrder == .failuresFirstThenDuration)

        let visibleFailed = failedState.filteredCases(using: initialFailed)
        #expect(visibleFailed.map(\.testName) == ["breaksOnTax"])

        let passingState = TestExplorerState(attempts: [
            TestAttemptRecord(
                taskPath: ":checkout:test",
                suiteName: "checkout.OrderTest",
                className: "checkout.OrderTest",
                testName: "passesSlow",
                outcome: .passed,
                duration: 0.90
            ),
            TestAttemptRecord(
                taskPath: ":checkout:test",
                suiteName: "checkout.OrderTest",
                className: "checkout.OrderTest",
                testName: "retriesOnce",
                attempt: 1,
                outcome: .failed,
                duration: 0.10,
                failureCount: 1
            ),
            TestAttemptRecord(
                taskPath: ":checkout:test",
                suiteName: "checkout.OrderTest",
                className: "checkout.OrderTest",
                testName: "retriesOnce",
                attempt: 2,
                outcome: .passed,
                duration: 0.20,
                retryEvidence: .confirmed
            )
        ])
        let initialPassing = TestExplorerState.initialFilter(for: passingState.cases)
        #expect(initialPassing.outcome == .all)
        #expect(initialPassing.sortOrder == .durationDescending)
        #expect(passingState.filteredCases(using: initialPassing).map(\.testName) == ["passesSlow", "retriesOnce"])
    }

    @Test func filtersSortAndKeepsDuplicateMethodNamesDistinctAcrossModules() throws {
        let catalogKey = ":catalog:test#CatalogSuite#OrderTest#verifiesOrder"
        let checkoutKey = ":checkout:test#CheckoutSuite#OrderTest#verifiesOrder"

        let run1 = makeDetail(
            offsetSeconds: 0,
            outcome: .failed,
            testExecutions: [
                TestAttemptRecord(
                    taskPath: ":catalog:test",
                    suiteName: "CatalogSuite",
                    className: "OrderTest",
                    testName: "verifiesOrder",
                    outcome: .passed,
                    duration: 0.15
                ),
                TestAttemptRecord(
                    taskPath: ":checkout:test",
                    suiteName: "CheckoutSuite",
                    className: "OrderTest",
                    testName: "verifiesOrder",
                    outcome: .failed,
                    duration: 0.85,
                    failureCount: 1
                ),
                TestAttemptRecord(
                    taskPath: ":checkout:test",
                    suiteName: "CheckoutSuite",
                    className: "CartTest",
                    testName: "skipsEmpty",
                    outcome: .skipped,
                    duration: 0.01
                ),
                TestAttemptRecord(
                    taskPath: ":catalog:test",
                    suiteName: "CatalogSuite",
                    className: "PriceTest",
                    testName: "roundsUp",
                    attempt: 1,
                    outcome: .failed,
                    duration: 0.25,
                    failureCount: 1
                ),
                TestAttemptRecord(
                    taskPath: ":catalog:test",
                    suiteName: "CatalogSuite",
                    className: "PriceTest",
                    testName: "roundsUp",
                    attempt: 2,
                    outcome: .passed,
                    duration: 0.20,
                    retryEvidence: .confirmed
                )
            ]
        )
        let run2 = makeDetail(
            offsetSeconds: 60,
            outcome: .failed,
            testExecutions: [
                TestAttemptRecord(
                    taskPath: ":catalog:test",
                    suiteName: "CatalogSuite",
                    className: "OrderTest",
                    testName: "verifiesOrder",
                    outcome: .passed,
                    duration: 0.20
                ),
                TestAttemptRecord(
                    taskPath: ":checkout:test",
                    suiteName: "CheckoutSuite",
                    className: "OrderTest",
                    testName: "verifiesOrder",
                    outcome: .failed,
                    duration: 1.10,
                    failureCount: 1
                )
            ]
        )

        let state = TestExplorerState(attempts: try #require(run1.report?.testExecutions))
        #expect(state.cases.count == 4)
        #expect(state.modules == [":catalog", ":checkout"])
        #expect(state.suites == ["CatalogSuite", "CheckoutSuite"])
        #expect(state.failedCount == 1)
        #expect(state.passedOnRetryCount == 1)
        #expect(state.passedCount == 1)
        #expect(state.skippedCount == 1)
        #expect(state.totalAttempts == 5)

        let catalogOnly = state.filteredCases(using: TestExplorerFilter(module: ":catalog", searchText: "verifiesOrder"))
        #expect(catalogOnly.count == 1)
        #expect(catalogOnly[0].id == catalogKey)
        #expect(catalogOnly[0].modulePath == ":catalog")
        #expect(catalogOnly[0].finalOutcome == .passed)

        let checkoutOnly = state.filteredCases(using: TestExplorerFilter(module: ":checkout", searchText: "verifiesOrder"))
        #expect(checkoutOnly.count == 1)
        #expect(checkoutOnly[0].id == checkoutKey)
        #expect(checkoutOnly[0].modulePath == ":checkout")
        #expect(checkoutOnly[0].finalOutcome == .failed)

        let suiteFiltered = state.filteredCases(using: TestExplorerFilter(suite: "CatalogSuite", outcome: .passedOnRetry))
        #expect(suiteFiltered.map(\.testName) == ["roundsUp"])

        let fastestFirst = state.filteredCases(using: TestExplorerFilter(sortOrder: .durationAscending))
        #expect(fastestFirst.map(\.testName) == ["skipsEmpty", "verifiesOrder", "roundsUp", "verifiesOrder"])
        #expect(fastestFirst.first?.modulePath == ":checkout")
        #expect(fastestFirst.last?.modulePath == ":checkout")

        let slowestFirst = state.filteredCases(using: TestExplorerFilter(sortOrder: .durationDescending))
        #expect(slowestFirst.first?.id == checkoutKey)

        let nameSorted = state.filteredCases(using: TestExplorerFilter(sortOrder: .nameAscending))
        #expect(nameSorted.map(\.id) == [
            ":checkout:test#CheckoutSuite#CartTest#skipsEmpty",
            catalogKey,
            checkoutKey,
            ":catalog:test#CatalogSuite#PriceTest#roundsUp"
        ])

        let histories = TestHistoryAnalyzer.analyze(details: [run1, run2])
        let catalogHistory = try #require(histories.first { $0.caseKey == catalogKey })
        let checkoutHistory = try #require(histories.first { $0.caseKey == checkoutKey })

        #expect(catalogHistory.modulePath == ":catalog")
        #expect(catalogHistory.failedRunCount == 0)
        #expect(catalogHistory.passedCleanCount == 2)
        #expect(catalogHistory.instability == .consistentPass)

        #expect(checkoutHistory.modulePath == ":checkout")
        #expect(checkoutHistory.failedRunCount == 2)
        #expect(checkoutHistory.passedCleanCount == 0)
        #expect(checkoutHistory.instability == .consistentFail)
    }

    @Test func computesPercentilesFailureCountsAndAttemptLinksAcrossFiveRuns() throws {
        let durations: [TimeInterval] = [0.10, 0.20, 0.30, 0.40, 1.00]
        let outcomes: [TestAttemptOutcome] = [.passed, .failed, .passed, .failed, .passed]
        var details: [BuildDetail] = []
        var runIDs: [UUID] = []

        for index in 0..<5 {
            let id = UUID()
            runIDs.append(id)
            details.append(
                makeDetail(
                    id: id,
                    offsetSeconds: Double(index * 100),
                    outcome: outcomes[index] == .failed ? .failed : .succeeded,
                    testExecutions: [
                        TestAttemptRecord(
                            taskPath: ":core:test",
                            suiteName: "CoreSuite",
                            className: "SyncTest",
                            testName: "syncsBatch",
                            outcome: outcomes[index],
                            duration: durations[index],
                            failureCount: outcomes[index] == .failed ? 1 : 0
                        )
                    ]
                )
            )
        }

        let key = ":core:test#CoreSuite#SyncTest#syncsBatch"
        let history = try #require(TestHistoryAnalyzer.history(for: key, in: details))
        let expectedPercentiles = try #require(TrendPercentiles(durations))

        #expect(history.runCount == 5)
        #expect(history.totalAttemptCount == 5)
        #expect(history.failedRunCount == 2)
        #expect(history.withinRunRetryCount == 0)
        #expect(history.passedCleanCount == 3)
        #expect(history.durationPercentiles == expectedPercentiles)
        #expect(history.instability == .inconsistentAcrossRuns)
        #expect(history.latestFailureRunID == runIDs[3])
        #expect(history.lastCleanPassRunID == runIDs[4])
        #expect(history.attemptLinks.map(\.runID) == runIDs.reversed())
    }

    @Test func distinguishesWithinRunRetryFromAcrossRunInconsistency() throws {
        // Case A: failed attempt 1 then passed attempt 2 in one run.
        let caseARun = makeDetail(
            offsetSeconds: 0,
            outcome: .succeeded,
            testExecutions: [
                TestAttemptRecord(
                    taskPath: ":app:test",
                    suiteName: "AppSuite",
                    className: "RetryCases",
                    testName: "caseA",
                    attempt: 1,
                    outcome: .failed,
                    duration: 0.4,
                    failureCount: 1
                ),
                TestAttemptRecord(
                    taskPath: ":app:test",
                    suiteName: "AppSuite",
                    className: "RetryCases",
                    testName: "caseA",
                    attempt: 2,
                    outcome: .passed,
                    duration: 0.2,
                    retryEvidence: .confirmed
                )
            ]
        )

        // Case B: passed cleanly in Run 1, failed in Run 2.
        let caseBRun1 = makeDetail(
            offsetSeconds: 10,
            outcome: .succeeded,
            testExecutions: [
                TestAttemptRecord(
                    taskPath: ":app:test",
                    suiteName: "AppSuite",
                    className: "RetryCases",
                    testName: "caseB",
                    outcome: .passed,
                    duration: 0.2
                )
            ]
        )
        let caseBRun2 = makeDetail(
            offsetSeconds: 20,
            outcome: .failed,
            testExecutions: [
                TestAttemptRecord(
                    taskPath: ":app:test",
                    suiteName: "AppSuite",
                    className: "RetryCases",
                    testName: "caseB",
                    outcome: .failed,
                    duration: 0.3,
                    failureCount: 1
                )
            ]
        )

        // Case C: both within-run retry AND across-run failure.
        let caseCRun1 = makeDetail(
            offsetSeconds: 30,
            outcome: .succeeded,
            testExecutions: [
                TestAttemptRecord(
                    taskPath: ":app:test",
                    suiteName: "AppSuite",
                    className: "RetryCases",
                    testName: "caseC",
                    attempt: 1,
                    outcome: .failed,
                    duration: 0.25,
                    failureCount: 1
                ),
                TestAttemptRecord(
                    taskPath: ":app:test",
                    suiteName: "AppSuite",
                    className: "RetryCases",
                    testName: "caseC",
                    attempt: 2,
                    outcome: .passed,
                    duration: 0.15,
                    retryEvidence: .confirmed
                )
            ]
        )
        let caseCRun2 = makeDetail(
            offsetSeconds: 40,
            outcome: .failed,
            testExecutions: [
                TestAttemptRecord(
                    taskPath: ":app:test",
                    suiteName: "AppSuite",
                    className: "RetryCases",
                    testName: "caseC",
                    outcome: .failed,
                    duration: 0.50,
                    failureCount: 1
                )
            ]
        )

        // Case A with an additional clean pass still stays withinRunRetry (no final pass/fail flip).
        let caseACleanRun = makeDetail(
            offsetSeconds: 50,
            outcome: .succeeded,
            testExecutions: [
                TestAttemptRecord(
                    taskPath: ":app:test",
                    suiteName: "AppSuite",
                    className: "RetryCases",
                    testName: "caseA",
                    outcome: .passed,
                    duration: 0.15
                )
            ]
        )

        let historyA = try #require(
            TestHistoryAnalyzer.history(for: ":app:test#AppSuite#RetryCases#caseA", in: [caseARun])
        )
        #expect(historyA.instability == .withinRunRetry)
        #expect(historyA.withinRunRetryCount == 1)
        #expect(historyA.failedRunCount == 0)
        #expect(historyA.totalAttemptCount == 2)
        #expect(historyA.attemptLinks.map(\.attempt) == [2, 1])

        let historyAWithClean = try #require(
            TestHistoryAnalyzer.history(for: ":app:test#AppSuite#RetryCases#caseA", in: [caseARun, caseACleanRun])
        )
        #expect(historyAWithClean.instability == .withinRunRetry)
        #expect(historyAWithClean.withinRunRetryCount == 1)
        #expect(historyAWithClean.passedCleanCount == 1)
        #expect(historyAWithClean.failedRunCount == 0)

        let historyB = try #require(
            TestHistoryAnalyzer.history(for: ":app:test#AppSuite#RetryCases#caseB", in: [caseBRun1, caseBRun2])
        )
        #expect(historyB.instability == .inconsistentAcrossRuns)
        #expect(historyB.withinRunRetryCount == 0)
        #expect(historyB.failedRunCount == 1)
        #expect(historyB.passedCleanCount == 1)

        let historyC = try #require(
            TestHistoryAnalyzer.history(for: ":app:test#AppSuite#RetryCases#caseC", in: [caseCRun1, caseCRun2])
        )
        #expect(historyC.instability == .bothWithinRunRetryAndAcrossRuns)
        #expect(historyC.withinRunRetryCount == 1)
        #expect(historyC.failedRunCount == 1)
    }

    @Test func ignoresRunsWithoutObservedTestExecutions() throws {
        let observedRun = makeDetail(
            offsetSeconds: 0,
            outcome: .succeeded,
            testExecutions: [
                TestAttemptRecord(
                    taskPath: ":core:test",
                    suiteName: "CoreSuite",
                    className: "CacheTest",
                    testName: "reusesEntry",
                    outcome: .passed,
                    duration: 0.12
                )
            ]
        )
        let restoredRun = makeDetail(offsetSeconds: 60, outcome: .succeeded, testExecutions: nil)
        let upToDateRun = makeDetail(offsetSeconds: 120, outcome: .succeeded, testExecutions: nil)

        let recordWithoutReport = BuildDetail(
            record: BuildRecord(
                id: UUID(),
                projectID: "sample",
                startedAt: baseDate.addingTimeInterval(180),
                duration: 2,
                outcome: .succeeded,
                requestedTasks: ["test"]
            ),
            report: nil
        )

        let histories = TestHistoryAnalyzer.analyze(details: [observedRun, restoredRun, upToDateRun, recordWithoutReport])
        #expect(histories.count == 1)
        let history = try #require(histories.first)
        #expect(history.runCount == 1)
        #expect(history.totalAttemptCount == 1)
        #expect(history.passedCleanCount == 1)
        #expect(history.skippedRunCount == 0)
        #expect(history.failedRunCount == 0)
        #expect(history.instability == .consistentPass)

        let onlySkipped = makeDetail(
            offsetSeconds: 240,
            outcome: .succeeded,
            testExecutions: [
                TestAttemptRecord(
                    taskPath: ":core:test",
                    suiteName: "CoreSuite",
                    className: "CacheTest",
                    testName: "deferredCase",
                    outcome: .skipped,
                    duration: 0
                )
            ]
        )
        let skippedHistory = try #require(
            TestHistoryAnalyzer.history(for: ":core:test#CoreSuite#CacheTest#deferredCase", in: [onlySkipped, restoredRun])
        )
        #expect(skippedHistory.runCount == 1)
        #expect(skippedHistory.skippedRunCount == 1)
        #expect(skippedHistory.instability == .skippedOnly)

        #expect(TestHistoryAnalyzer.analyze(details: [restoredRun, upToDateRun, recordWithoutReport]).isEmpty)
    }

    @Test func preservesDistinctSuitesAmbiguousRepeatsAndExcludesCachedOrUpToDateTasks() throws {
        let shop = TestAttemptRecord(
            taskPath: ":distinctSuitesTest",
            suiteName: "shop",
            className: "lab.SharedOrderCase",
            testName: "verifiesCheckout",
            attempt: 1,
            outcome: .failed,
            duration: 0.2,
            failureCount: 1
        )
        let orders = TestAttemptRecord(
            taskPath: ":distinctSuitesTest",
            suiteName: "orders",
            className: "lab.SharedOrderCase",
            testName: "verifiesCheckout",
            attempt: 1,
            outcome: .passed,
            duration: 0.1
        )
        let ambiguousFail = TestAttemptRecord(
            taskPath: ":separateTest",
            suiteName: "lab.RetryTest",
            className: "lab.RetryTest",
            testName: "verifiesOrder",
            attempt: 1,
            outcome: .failed,
            duration: 0.2,
            failureCount: 1,
            retryEvidence: .none
        )
        let ambiguousPass = TestAttemptRecord(
            taskPath: ":separateTest",
            suiteName: "lab.RetryTest",
            className: "lab.RetryTest",
            testName: "verifiesOrder",
            attempt: 2,
            outcome: .passed,
            duration: 0.15,
            retryEvidence: .ambiguous
        )

        let state = TestExplorerState(
            attempts: [shop, orders, ambiguousFail, ambiguousPass],
            coverageState: .partial
        )
        #expect(state.cases.count == 3)
        #expect(state.failedCount == 2)
        #expect(state.passedOnRetryCount == 0)
        #expect(state.ambiguousRepeatCount == 1)
        #expect(state.passedCount == 1)
        #expect(state.hasIncompleteCoverage == true)

        let shopSummary = try #require(state.cases.first { $0.suiteName == "shop" })
        let ordersSummary = try #require(state.cases.first { $0.suiteName == "orders" })
        let ambiguousSummary = try #require(state.cases.first { $0.taskPath == ":separateTest" })
        #expect(shopSummary.finalOutcome == .failed && !shopSummary.hasAmbiguousRepeat)
        #expect(ordersSummary.finalOutcome == .passed && !ordersSummary.hasAmbiguousRepeat)
        #expect(ambiguousSummary.finalOutcome == .failed)
        #expect(ambiguousSummary.passedOnRetry == false)
        #expect(ambiguousSummary.hasAmbiguousRepeat == true)

        let run = makeDetail(
            offsetSeconds: 0,
            outcome: .failed,
            testExecutions: [shop, orders, ambiguousFail, ambiguousPass]
        )
        let histories = TestHistoryAnalyzer.analyze(details: [run])
        #expect(histories.count == 3)
        #expect(histories.first { $0.caseKey == shop.caseKey }?.failedRunCount == 1)
        #expect(histories.first { $0.caseKey == orders.caseKey }?.passedCleanCount == 1)
        let ambiguousHistory = try #require(histories.first { $0.caseKey == ambiguousFail.caseKey })
        #expect(ambiguousHistory.failedRunCount == 1)
        #expect(ambiguousHistory.withinRunRetryCount == 0)
        #expect(ambiguousHistory.instability == .consistentFail)

        // Failure grouping preserves ambiguous repeat failure and disambiguates suite names.
        let sigs = FailureClassifier.classify(detail: run)
        #expect(sigs.count == 2)
        #expect(sigs.contains { $0.testCaseKey == shop.caseKey && $0.title.contains("shop") })
        #expect(sigs.contains { $0.testCaseKey == ambiguousFail.caseKey })

        // History excludes executions attached to tasks reported as fromCache or upToDate.
        for nonExecuted in [TaskResult.fromCache, TaskResult.upToDate] {
            let record = BuildRecord(
                projectID: "sample",
                startedAt: baseDate.addingTimeInterval(300),
                duration: 1,
                outcome: .succeeded,
                requestedTasks: [":distinctSuitesTest"]
            )
            let report = ProfileReport(
                sourcePath: "scan.json",
                startedAt: record.startedAt,
                requestedTasks: [":distinctSuitesTest"],
                summary: ProfileSummary(
                    totalBuildTime: 1,
                    startup: 0,
                    settingsAndBuildSrc: 0,
                    loadingProjects: 0,
                    configuringProjects: 0,
                    artifactTransforms: 0,
                    taskExecution: 1
                ),
                configuration: [],
                dependencyResolution: [],
                artifactTransforms: [],
                projectTotals: [],
                tasks: [ProfileTask(path: ":distinctSuitesTest", duration: 1, result: nonExecuted)],
                declaredOutcome: .succeeded,
                testExecutions: [orders]
            )
            let excludedDetail = BuildDetail(record: record, report: report)
            #expect(TestHistoryAnalyzer.analyze(details: [excludedDetail]).isEmpty)
        }
    }
}
