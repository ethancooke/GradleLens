import Foundation
import Testing
@testable import GradleLens
@testable import GradleLensCore

@Suite("Run investigation", .enabled(if: ProcessInfo.processInfo.environment["GRADLELENS_LAB"] != nil))
@MainActor
struct BuildLabAppTests {
    @Test func compareAndReturn() async throws {
        let dir = try #require(ProcessInfo.processInfo.environment["GRADLELENS_LAB"])
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let vm = AppViewModel(reviewMode: true, defaults: defaults)
        await vm.bootstrap()
        await vm.openProject(at: URL(filePath: dir))
        vm.dismissCaptureOnboarding()
        #expect(defaults.object(forKey: "GradleLens.lastProjectPath") == nil)
        #expect(defaults.object(forKey: "GradleLens.capturePrompted") == nil)
        #expect(vm.importIssues.isEmpty)
        try #require(vm.builds.count == 12)
        #expect(vm.selectedBuild?.outcome == .failed)
        vm.outcomeFilter = .failed
        await vm.compareWithPrevious()
        #expect(vm.comparison?.baseline.outcome == .succeeded)
        #expect(vm.comparison?.canCompareDuration == false)
        let baseline = vm.compareBaselineID
        await vm.refresh()
        #expect(vm.compareBaselineID == baseline)
        vm.showTrends()
        let snapshot = try #require(vm.trendSnapshot)
        #expect(snapshot.stats.failed == 2)
        #expect(snapshot.stats.included == 6)
        await vm.openTrendRun(vm.builds[9].id)
        #expect(!vm.showingTrends && vm.returningToTrend)
        #expect(vm.recentChange?.cacheFlips.count == 2)
        await vm.compareWithPrevious()
        #expect(vm.comparison?.cacheFlips.count == 2)
        #expect(vm.comparison?.canCompareDuration == true)
    }
}
