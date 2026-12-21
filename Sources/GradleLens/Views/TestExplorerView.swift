import GradleLensCore
import Observation
import SwiftUI

@Observable
final class TestExplorerModel {
    private(set) var state: TestExplorerState
    private(set) var historiesByCaseKey: [String: TestCaseHistory]
    var filter: TestExplorerFilter
    var selectedCaseID: String?

    init(
        attempts: [TestAttemptRecord],
        histories: [TestCaseHistory] = [],
        coverageState: EvidenceState? = nil
    ) {
        let initialState = TestExplorerState(attempts: attempts, coverageState: coverageState)
        let initialFilter = TestExplorerState.initialFilter(for: initialState.cases)
        self.state = initialState
        self.historiesByCaseKey = Dictionary(
            histories.map { ($0.caseKey, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        self.filter = initialFilter
        self.selectedCaseID = initialState.filteredCases(using: initialFilter).first?.id
    }

    convenience init(detail: BuildDetail, histories: [TestCaseHistory] = []) {
        self.init(
            attempts: detail.report?.testExecutions ?? [],
            histories: histories,
            coverageState: detail.record.context.effectiveCoverage.tests
        )
    }

    var filteredCases: [TestCaseSummary] {
        state.filteredCases(using: filter)
    }

    var availableSuites: [String] {
        state.suites(in: filter.module)
    }

    var selectedCase: TestCaseSummary? {
        guard let selectedCaseID else { return nil }
        return state.cases.first { $0.id == selectedCaseID }
    }

    var selectedHistory: TestCaseHistory? {
        selectedCaseID.flatMap { historiesByCaseKey[$0] }
    }

    func update(
        attempts: [TestAttemptRecord],
        histories: [TestCaseHistory] = [],
        coverageState: EvidenceState? = nil
    ) {
        let nextState = TestExplorerState(attempts: attempts, coverageState: coverageState ?? state.coverageState)
        self.state = nextState
        self.historiesByCaseKey = Dictionary(
            histories.map { ($0.caseKey, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        if let module = filter.module, !nextState.modules.contains(module) {
            filter.module = nil
        }
        if let suite = filter.suite, !nextState.suites(in: filter.module).contains(suite) {
            filter.suite = nil
        }
        if let currentID = selectedCaseID, nextState.cases.contains(where: { $0.id == currentID }) {
            return
        }
        selectedCaseID = nextState.filteredCases(using: filter).first?.id
    }

    func selectModule(_ module: String?) {
        filter.module = module
        if let suite = filter.suite, !state.suites(in: module).contains(suite) {
            filter.suite = nil
        }
        ensureVisibleSelectionIfNeeded()
    }

    func selectOutcome(_ outcome: TestExplorerOutcomeFilter) {
        filter.outcome = outcome
        ensureVisibleSelectionIfNeeded()
    }

    func clearFilters() {
        filter = TestExplorerFilter(
            outcome: .all,
            sortOrder: state.failedCount > 0 ? .failuresFirstThenDuration : .durationDescending
        )
        ensureVisibleSelectionIfNeeded()
    }

    private func ensureVisibleSelectionIfNeeded() {
        let visible = filteredCases
        if let selectedCaseID, visible.contains(where: { $0.id == selectedCaseID }) {
            return
        }
        selectedCaseID = visible.first?.id
    }
}

struct TestExplorerView: View {
    @Bindable var model: TestExplorerModel
    let onSelectRun: ((UUID) -> Void)?

    init(model: TestExplorerModel, onSelectRun: ((UUID) -> Void)? = nil) {
        self.model = model
        self.onSelectRun = onSelectRun
    }

    init(
        attempts: [TestAttemptRecord],
        histories: [TestCaseHistory] = [],
        coverageState: EvidenceState? = nil,
        onSelectRun: ((UUID) -> Void)? = nil
    ) {
        self.model = TestExplorerModel(attempts: attempts, histories: histories, coverageState: coverageState)
        self.onSelectRun = onSelectRun
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            summaryHeader
            if model.state.cases.isEmpty {
                emptyRunState
            } else {
                filterBar
                explorerSplit
            }
        }
    }

    private var summaryHeader: some View {
        RunPanel {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Test explorer")
                        .font(.headline)
                    Text(summaryHeadline)
                        .font(.callout)
                        .foregroundStyle(
                            model.state.failedCount > 0 || model.state.ambiguousRepeatCount > 0 || model.state.hasIncompleteCoverage
                                ? .primary
                                : .secondary
                        )
                }
                Spacer()
                if model.state.totalAttempts > model.state.cases.count {
                    Text("\(model.state.totalAttempts) attempts across \(model.state.cases.count) tests")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 105), spacing: 12)], alignment: .leading, spacing: 10) {
                RunMetric("Tests", model.state.cases.count.formatted())
                RunMetric("Failed", model.state.failedCount.formatted())
                RunMetric("Passed on retry", model.state.passedOnRetryCount.formatted())
                if model.state.ambiguousRepeatCount > 0 {
                    RunMetric("Unconfirmed repeats", model.state.ambiguousRepeatCount.formatted())
                }
                RunMetric("Passed", model.state.passedCount.formatted())
                RunMetric("Skipped", model.state.skippedCount.formatted())
                if model.state.unknownCount > 0 {
                    RunMetric("Unknown", model.state.unknownCount.formatted())
                }
                RunMetric("Attempts", model.state.totalAttempts.formatted())
            }
        }
    }

    private var summaryHeadline: String {
        if model.state.cases.isEmpty {
            if model.state.coverageState == .partial {
                return "Test capture was partial; no complete test executions were recorded for this run."
            }
            return "No observed test executions were recorded for this run."
        }
        var notes: [String] = []
        if model.state.failedCount > 0 {
            let label = model.state.failedCount == 1 ? "1 test failed" : "\(model.state.failedCount) tests failed"
            let moduleCount = Set(model.state.cases.filter { $0.finalOutcome == .failed }.map(\.modulePath)).count
            let moduleLabel = moduleCount == 1 ? "1 module" : "\(moduleCount) modules"
            notes.append("\(label) across \(moduleLabel). Filtered to failures first.")
        }
        if model.state.ambiguousRepeatCount > 0 {
            let label = model.state.ambiguousRepeatCount == 1
                ? "1 test repeated without retry confirmation"
                : "\(model.state.ambiguousRepeatCount) tests repeated without retry confirmation"
            notes.append("\(label).")
        }
        if model.state.hasIncompleteCoverage {
            if model.state.unknownCount > 0 {
                let label = model.state.unknownCount == 1
                    ? "1 test has an unknown outcome"
                    : "\(model.state.unknownCount) tests have unknown outcomes"
                notes.append("\(label).")
            } else if model.state.coverageState == .partial {
                notes.append("Test coverage is partial.")
            } else if model.state.coverageState == .missing {
                notes.append("Test coverage is incomplete.")
            }
        }
        if !notes.isEmpty {
            return notes.joined(separator: " ")
        }
        if model.state.passedOnRetryCount > 0 {
            let label = model.state.passedOnRetryCount == 1
                ? "1 test passed on confirmed retry within this run"
                : "\(model.state.passedOnRetryCount) tests passed on confirmed retry within this run"
            return "No final failures. \(label)."
        }
        return "All executed tests finished without failures."
    }

    private var filterBar: some View {
        RunPanel {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(TestExplorerOutcomeFilter.allCases) { outcome in
                        outcomeChip(outcome)
                    }
                }
                .padding(.vertical, 1)
            }

            HStack(spacing: 10) {
                Picker(
                    "Module",
                    selection: Binding(
                        get: { model.filter.module },
                        set: { model.selectModule($0) }
                    )
                ) {
                    Text("All modules").tag(String?.none)
                    ForEach(model.state.modules, id: \.self) { module in
                        Text(module).tag(Optional(module))
                    }
                }
                .frame(maxWidth: 190)
                .accessibilityLabel("Filter by module")

                Picker("Suite", selection: $model.filter.suite) {
                    Text("All suites").tag(String?.none)
                    ForEach(model.availableSuites, id: \.self) { suite in
                        Text(suite).tag(Optional(suite))
                    }
                }
                .frame(maxWidth: 210)
                .accessibilityLabel("Filter by suite")

                Picker("Sort", selection: $model.filter.sortOrder) {
                    ForEach(TestExplorerSortOrder.allCases) { order in
                        Text(order.displayName).tag(order)
                    }
                }
                .frame(maxWidth: 170)
                .accessibilityLabel("Sort test cases")

                Spacer(minLength: 8)

                TextField("Find test, class, or module", text: $model.filter.searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 180, maxWidth: 260)
                    .accessibilityLabel("Search tests by name, class, suite, or module")
            }
        }
    }

    private func outcomeChip(_ outcome: TestExplorerOutcomeFilter) -> some View {
        let isSelected = model.filter.outcome == outcome
        let count = model.state.count(for: outcome)
        return Button {
            model.selectOutcome(outcome)
        } label: {
            HStack(spacing: 5) {
                Text(outcome.displayName)
                Text("\(count)")
                    .monospacedDigit()
                    .foregroundStyle(isSelected ? .primary : .secondary)
            }
            .font(.callout.weight(isSelected ? .semibold : .regular))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                isSelected ? chipAccent(outcome).opacity(0.20) : Color.secondary.opacity(0.10),
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .stroke(isSelected ? chipAccent(outcome).opacity(0.55) : Color.clear, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(outcome.displayName), \(count) tests")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var explorerSplit: some View {
        let visibleCases = model.filteredCases
        return HStack(alignment: .top, spacing: 14) {
            caseListPanel(visibleCases)
                .frame(minWidth: 320, maxWidth: .infinity)
            detailPanel
                .frame(minWidth: 300, maxWidth: 420)
        }
    }

    private func caseListPanel(_ visibleCases: [TestCaseSummary]) -> some View {
        RunPanel {
            HStack {
                Text("Cases (\(visibleCases.count))")
                    .font(.headline)
                Spacer()
                if model.filter.module != nil || model.filter.suite != nil
                    || model.filter.outcome != .all
                    || !model.filter.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button("Show all") {
                        model.clearFilters()
                    }
                    .font(.caption)
                }
            }

            if visibleCases.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("No tests match the active filters.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Button("Show all tests") {
                        model.clearFilters()
                    }
                }
                .padding(.vertical, 12)
            } else {
                Divider()
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(visibleCases) { testCase in
                            testCaseRow(testCase)
                            if testCase.id != visibleCases.last?.id {
                                Divider()
                            }
                        }
                    }
                }
                .frame(minHeight: 220, maxHeight: 480)
            }
        }
    }

    private func testCaseRow(_ testCase: TestCaseSummary) -> some View {
        let isSelected = model.selectedCaseID == testCase.id
        return Button {
            model.selectedCaseID = testCase.id
        } label: {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(testCase.displayName)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    HStack(spacing: 8) {
                        Text(testCase.modulePath)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if !testCase.suiteName.isEmpty && testCase.suiteName != testCase.className {
                            Text(testCase.suiteName)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        if testCase.hasAmbiguousRepeat {
                            Text("Repeated without retry confirmation")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        } else if testCase.attemptCount > 1 {
                            Text("\(testCase.attemptCount) attempts")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer(minLength: 8)
                caseOutcomeBadge(testCase)
                Text(DurationFormat.display(testCase.totalDuration))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.primary)
                    .frame(minWidth: 66, alignment: .trailing)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
            .background(
                isSelected ? Color.accentColor.opacity(0.14) : Color.clear,
                in: RoundedRectangle(cornerRadius: 8)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            "\(testCase.displayName) in \(testCase.modulePath), \(caseOutcomeText(testCase)), \(DurationFormat.display(testCase.totalDuration))"
        )
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private var detailPanel: some View {
        if let testCase = model.selectedCase {
            VStack(alignment: .leading, spacing: 14) {
                selectedCasePanel(testCase)
                if let history = model.selectedHistory {
                    historyPanel(history)
                }
            }
        } else {
            RunPanel {
                Text("Select a test case")
                    .font(.headline)
                Text("Choose a test on the left to inspect its attempts in this run and any recorded history.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func selectedCasePanel(_ testCase: TestCaseSummary) -> some View {
        RunPanel {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(testCase.displayName)
                        .font(.headline)
                        .textSelection(.enabled)
                    Text(testCase.taskPath)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                Spacer()
                caseOutcomeBadge(testCase)
            }

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                GridRow {
                    Text("Module").font(.caption).foregroundStyle(.secondary)
                    Text(testCase.modulePath).font(.caption.monospaced()).textSelection(.enabled)
                }
                GridRow {
                    Text("Suite").font(.caption).foregroundStyle(.secondary)
                    Text(testCase.suiteName).font(.caption.monospaced()).textSelection(.enabled)
                }
                GridRow {
                    Text("Total time").font(.caption).foregroundStyle(.secondary)
                    Text(DurationFormat.display(testCase.totalDuration)).font(.caption.monospacedDigit())
                }
                GridRow {
                    Text("Key").font(.caption).foregroundStyle(.secondary)
                    Text(testCase.caseKey).font(.caption.monospaced()).lineLimit(2).textSelection(.enabled)
                }
            }

            if testCase.hasAmbiguousRepeat {
                badgeLabel("Repeated without retry confirmation", systemImage: "exclamationmark.triangle.fill", color: .orange)
            }

            Divider()

            Text("Attempts in this run (\(testCase.attempts.count))")
                .font(.subheadline.weight(.semibold))

            ForEach(testCase.attempts) { attempt in
                HStack(spacing: 8) {
                    Text("Attempt \(attempt.attempt)")
                        .font(.callout.monospacedDigit().weight(.medium))
                    if let offset = attempt.startOffset {
                        Text("+\(DurationFormat.display(offset))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    if attempt.retryEvidence == .confirmed {
                        Text("Confirmed retry")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    } else if attempt.retryEvidence == .ambiguous {
                        Text("Unconfirmed repeat")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if attempt.failureCount > 0 {
                        Text(attempt.failureCount == 1 ? "1 failure" : "\(attempt.failureCount) failures")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                    attemptOutcomeBadge(attempt.outcome)
                    Text(DurationFormat.display(attempt.duration))
                        .font(.caption.monospacedDigit())
                        .frame(minWidth: 56, alignment: .trailing)
                }
            }
        }
    }

    private func historyPanel(_ history: TestCaseHistory) -> some View {
        RunPanel {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Test history")
                    .font(.headline)
                Spacer()
                instabilityBadge(history.instability)
            }

            Text(history.instability.explanation)
                .font(.caption)
                .foregroundStyle(.secondary)

            if let percentiles = history.durationPercentiles {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 8)], alignment: .leading, spacing: 8) {
                    RunMetric("P50", DurationFormat.display(percentiles.p50))
                    RunMetric("P90", DurationFormat.display(percentiles.p90))
                    RunMetric("P99", DurationFormat.display(percentiles.p99))
                    RunMetric("Samples", percentiles.count.formatted())
                }
                if percentiles.count < 10 {
                    Label("Sparse tail: P90 and P99 are based on \(percentiles.count) observed runs.", systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 12) {
                LabeledContent("Failed runs", value: "\(history.failedRunCount)")
                LabeledContent("Within-run retries", value: "\(history.withinRunRetryCount)")
                LabeledContent("Clean passes", value: "\(history.passedCleanCount)")
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)

            if let onSelectRun, (history.latestFailureRunID != nil || history.lastCleanPassRunID != nil) {
                HStack(spacing: 8) {
                    if let failureID = history.latestFailureRunID {
                        Button("Latest failure") {
                            onSelectRun(failureID)
                        }
                        .font(.caption)
                    }
                    if let passID = history.lastCleanPassRunID {
                        Button("Last clean pass") {
                            onSelectRun(passID)
                        }
                        .font(.caption)
                    }
                }
            }

            Divider()

            Text("Attempt links (\(history.attemptLinks.count))")
                .font(.subheadline.weight(.semibold))

            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(history.attemptLinks) { link in
                        attemptLinkRow(link)
                    }
                }
            }
            .frame(maxHeight: 200)

            Text("Runs without observed test executions (up-to-date or restored) are excluded.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func attemptLinkRow(_ link: TestAttemptLink) -> some View {
        let content = HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(link.startedAt.runTimestamp)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.primary)
                Text("Attempt \(link.attempt) · \(link.taskPath)")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            attemptOutcomeBadge(link.outcome)
            Text(DurationFormat.display(link.duration))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.primary)
                .frame(minWidth: 52, alignment: .trailing)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))

        if let onSelectRun {
            Button {
                onSelectRun(link.runID)
            } label: {
                content
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
                "Open run from \(link.startedAt.runTimestamp), attempt \(link.attempt), \(link.outcome.displayName), \(DurationFormat.display(link.duration))"
            )
        } else {
            content
        }
    }

    private var emptyRunState: some View {
        RunPanel {
            Text("No observed test executions")
                .font(.headline)
            Text("This run did not record any executed test attempts. Up-to-date and cache-restored test tasks do not emit new execution events.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private func caseOutcomeText(_ testCase: TestCaseSummary) -> String {
        if testCase.passedOnRetry { return "Passed on retry" }
        if testCase.hasAmbiguousRepeat && testCase.finalOutcome != .failed {
            return "\(testCase.finalOutcome.displayName) (repeated without retry confirmation)"
        }
        return testCase.finalOutcome.displayName
    }

    private func caseOutcomeBadge(_ testCase: TestCaseSummary) -> some View {
        if testCase.passedOnRetry {
            return AnyView(badgeLabel("Passed on retry", systemImage: "arrow.clockwise.circle.fill", color: .orange))
        }
        if testCase.hasAmbiguousRepeat && testCase.finalOutcome != .failed {
            return AnyView(badgeLabel("Repeated", systemImage: "exclamationmark.triangle.fill", color: .orange))
        }
        return AnyView(attemptOutcomeBadge(testCase.finalOutcome))
    }

    private func attemptOutcomeBadge(_ outcome: TestAttemptOutcome) -> some View {
        switch outcome {
        case .passed:
            badgeLabel("Passed", systemImage: "checkmark.circle.fill", color: .green)
        case .failed:
            badgeLabel("Failed", systemImage: "xmark.circle.fill", color: .red)
        case .skipped:
            badgeLabel("Skipped", systemImage: "minus.circle", color: .secondary)
        case .unknown:
            badgeLabel("Unknown", systemImage: "questionmark.circle", color: .secondary)
        }
    }

    private func instabilityBadge(_ kind: TestInstabilityKind) -> some View {
        let color: Color = switch kind {
        case .consistentPass: .green
        case .consistentFail: .red
        case .withinRunRetry: .orange
        case .inconsistentAcrossRuns: .purple
        case .bothWithinRunRetryAndAcrossRuns: .red
        case .skippedOnly, .insufficientData: .secondary
        }
        let icon = switch kind {
        case .consistentPass: "checkmark.circle.fill"
        case .consistentFail: "xmark.octagon.fill"
        case .withinRunRetry: "arrow.clockwise.circle.fill"
        case .inconsistentAcrossRuns: "arrow.left.arrow.right.circle.fill"
        case .bothWithinRunRetryAndAcrossRuns: "exclamationmark.triangle.fill"
        case .skippedOnly: "minus.circle"
        case .insufficientData: "questionmark.circle"
        }
        return badgeLabel(kind.displayName, systemImage: icon, color: color)
    }

    private func badgeLabel(_ text: String, systemImage: String, color: Color) -> some View {
        Label(text, systemImage: systemImage)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
            .fixedSize()
    }

    private func chipAccent(_ outcome: TestExplorerOutcomeFilter) -> Color {
        switch outcome {
        case .all: .accentColor
        case .failed: .red
        case .passedOnRetry: .orange
        case .passed: .green
        case .skipped: .secondary
        }
    }
}
