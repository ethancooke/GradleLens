import GradleLensCore
import Observation
import SwiftUI

@Observable
final class DependencyExplorerModel {
    private(set) var state: DependencyExplorerState
    var filter: DependencyExplorerFilter
    var selectedComponentID: String?

    init(state: DependencyExplorerState) {
        self.state = state
        self.filter = DependencyExplorerFilter()
        self.selectedComponentID = state.components.first?.id
    }

    convenience init(graphs: [ResolvedConfigurationGraph], coverage: EvidenceState = .observed) {
        self.init(state: DependencyExplorerState(graphs: graphs, coverage: coverage))
    }

    var filteredComponents: [DependencyComponentSummary] {
        state.search(using: filter)
    }

    var availableConfigurations: [String] {
        state.configurations(in: filter.moduleFilter)
    }

    var selectedComponent: DependencyComponentSummary? {
        guard let selectedComponentID else { return nil }
        return state.components.first { $0.id == selectedComponentID }
    }

    var hasActiveFilters: Bool {
        !filter.isDefault
    }

    func displayedPaths(for component: DependencyComponentSummary) -> [DependencyPath] {
        component.filteredPaths(using: filter)
    }

    func update(graphs: [ResolvedConfigurationGraph], coverage: EvidenceState = .observed) {
        let nextState = DependencyExplorerState(graphs: graphs, coverage: coverage)
        self.state = nextState
        if let module = filter.moduleFilter, !nextState.modules.contains(module) {
            filter.moduleFilter = nil
        }
        if let configuration = filter.configurationFilter,
            !nextState.configurations(in: filter.moduleFilter).contains(configuration)
        {
            filter.configurationFilter = nil
        }
        if let currentID = selectedComponentID,
            nextState.components.contains(where: { $0.id == currentID })
        {
            return
        }
        selectedComponentID = nextState.search(using: filter).first?.id
    }

    func selectModule(_ module: String?) {
        filter.moduleFilter = module
        if let configuration = filter.configurationFilter,
            !state.configurations(in: module).contains(configuration)
        {
            filter.configurationFilter = nil
        }
        ensureVisibleSelectionIfNeeded()
    }

    func clearFilters() {
        filter = DependencyExplorerFilter()
        ensureVisibleSelectionIfNeeded()
    }

    func ensureVisibleSelectionIfNeeded() {
        let visible = filteredComponents
        if let selectedComponentID, visible.contains(where: { $0.id == selectedComponentID }) {
            return
        }
        selectedComponentID = visible.first?.id
    }
}

struct DependencyExplorerView: View {
    @Bindable var model: DependencyExplorerModel

    init(model: DependencyExplorerModel) {
        self.model = model
    }

    init(graphs: [ResolvedConfigurationGraph], coverage: EvidenceState = .observed) {
        self.model = DependencyExplorerModel(graphs: graphs, coverage: coverage)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            summaryHeader
            if model.state.components.isEmpty {
                emptyCoverageState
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
                    Text("Dependency path explorer")
                        .font(.headline)
                    Text(summaryHeadline)
                        .font(.callout)
                        .foregroundStyle(hasFlaggedComponents ? .primary : .secondary)
                }
                Spacer()
                coverageBadge
            }

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 110), spacing: 12)],
                alignment: .leading,
                spacing: 10
            ) {
                RunMetric("Components", model.state.components.count.formatted())
                RunMetric("Configurations", model.state.configurationCount.formatted())
                RunMetric("Conflicts", model.state.totalConflictCount.formatted())
                RunMetric("Unresolved", model.state.totalUnresolvedCount.formatted())
                RunMetric("Modules", model.state.modules.count.formatted())
            }
        }
    }

    private var hasFlaggedComponents: Bool {
        model.state.totalConflictCount > 0 || model.state.totalUnresolvedCount > 0
    }

    private var summaryHeadline: String {
        switch model.state.coverage {
        case .missing:
            return "Dependency graph not captured (configuration cache reused or disabled)."
        case .disabled:
            return "Dependency graph capture is disabled for this run."
        case .partial where model.state.components.isEmpty:
            return "Dependency resolution was partially observed without component edges."
        case .empty:
            return "Observed empty graph (0 dependencies)."
        case .observed, .partial:
            if model.state.components.isEmpty {
                return "Observed empty graph (0 dependencies)."
            }
            var parts: [String] = []
            if model.state.totalUnresolvedCount > 0 {
                parts.append(
                    model.state.totalUnresolvedCount == 1
                        ? "1 unresolved request"
                        : "\(model.state.totalUnresolvedCount) unresolved requests"
                )
            }
            if model.state.totalConflictCount > 0 {
                parts.append(
                    model.state.totalConflictCount == 1
                        ? "1 conflict edge"
                        : "\(model.state.totalConflictCount) conflict edges"
                )
            }
            let base = model.state.components.count == 1
                ? "1 component across \(model.state.configurationCount) configuration"
                : "\(model.state.components.count) components across \(model.state.configurationCount) configurations"
            return parts.isEmpty ? base : "\(base). \(parts.joined(separator: ", "))."
        }
    }

    private var coverageBadge: some View {
        let label = model.state.coverage.rawValue
        let color: Color = switch model.state.coverage {
        case .observed: .teal
        case .empty: .secondary
        case .partial: .orange
        case .missing, .disabled: .secondary
        }
        return Text(label)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.16), in: Capsule())
            .foregroundStyle(color)
            .accessibilityLabel("Dependency graph coverage: \(label)")
    }

    private var emptyCoverageState: some View {
        RunPanel {
            let content = emptyStateCopy
            VStack(alignment: .leading, spacing: 6) {
                Label(content.title, systemImage: content.symbol)
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text(content.detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var emptyStateCopy: (title: String, symbol: String, detail: String) {
        switch model.state.coverage {
        case .missing:
            (
                "Dependency graph not captured (configuration cache reused or disabled)",
                "questionmark.circle",
                "No resolved dependency graph was recorded for this run. When Gradle reuses the configuration cache or capture does not observe resolution, missing data is kept separate from an empty graph."
            )
        case .disabled:
            (
                "Dependency graph not captured (capture disabled)",
                "slash.circle",
                "Optional dependency graph capture was disabled for this build. Enable it in capture settings to record resolved configurations on future runs."
            )
        case .partial:
            (
                "Partial dependency coverage (no edges recorded)",
                "exclamationmark.circle",
                "Resolution coverage was partial and no dependency edges were recorded. Do not treat missing libraries as removed."
            )
        case .empty, .observed:
            (
                "Observed empty graph (0 dependencies)",
                "tray",
                "Gradle resolved \(model.state.configurationCount) configuration(s) during this build and reported 0 dependency edges."
            )
        }
    }

    private var filterBar: some View {
        RunPanel {
            HStack(spacing: 10) {
                TextField("Search by group, artifact or coordinate", text: $model.filter.searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 220, maxWidth: .infinity)
                    .accessibilityLabel("Search by group, artifact or coordinate")

                Picker(
                    "Module",
                    selection: Binding(
                        get: { model.filter.moduleFilter },
                        set: { model.selectModule($0) }
                    )
                ) {
                    Text("All modules").tag(String?.none)
                    ForEach(model.state.modules, id: \.self) { module in
                        Text(module).tag(Optional(module))
                    }
                }
                .frame(maxWidth: 190)
                .accessibilityLabel("Filter by requesting module")

                Picker("Configuration", selection: $model.filter.configurationFilter) {
                    Text("All configurations").tag(String?.none)
                    ForEach(model.availableConfigurations, id: \.self) { configuration in
                        Text(configuration).tag(Optional(configuration))
                    }
                }
                .frame(maxWidth: 240)
                .accessibilityLabel("Filter by configuration")
            }

            HStack(spacing: 16) {
                Toggle("Conflicts only", isOn: $model.filter.conflictsOnly)
                    .toggleStyle(.checkbox)
                    .accessibilityLabel("Show only components with version conflicts")

                Toggle("Unresolved only", isOn: $model.filter.unresolvedOnly)
                    .toggleStyle(.checkbox)
                    .accessibilityLabel("Show only unresolved dependency requests")

                Spacer()

                if model.hasActiveFilters {
                    Button("Show all") {
                        model.clearFilters()
                    }
                    .font(.caption)
                }
            }
        }
    }

    private var explorerSplit: some View {
        let visibleComponents = model.filteredComponents
        return HStack(alignment: .top, spacing: 14) {
            componentListPanel(visibleComponents)
                .frame(minWidth: 320, maxWidth: .infinity)
            detailPanel
                .frame(minWidth: 360, maxWidth: .infinity)
        }
    }

    private func componentListPanel(_ visibleComponents: [DependencyComponentSummary]) -> some View {
        RunPanel {
            HStack {
                Text("Components (\(visibleComponents.count))")
                    .font(.headline)
                Spacer()
                if model.hasActiveFilters {
                    Button("Reset filters") {
                        model.clearFilters()
                    }
                    .font(.caption)
                }
            }

            if visibleComponents.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("No dependencies match the active filters.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Button("Show all dependencies") {
                        model.clearFilters()
                    }
                }
                .padding(.vertical, 12)
            } else {
                Divider()
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(visibleComponents) { component in
                            componentRow(component)
                            if component.id != visibleComponents.last?.id {
                                Divider()
                            }
                        }
                    }
                }
                .frame(minHeight: 240, maxHeight: 520)
            }
        }
    }

    private func componentRow(_ component: DependencyComponentSummary) -> some View {
        let isSelected = model.selectedComponentID == component.id
        let versionSummary = component.selectedVersions.isEmpty
            ? "Unresolved"
            : component.selectedVersions.joined(separator: ", ")
        let moduleCount = component.requestingModules.count
        let moduleLabel = moduleCount == 1 ? "1 module" : "\(moduleCount) modules"

        return Button {
            model.selectedComponentID = component.id
        } label: {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(component.moduleID)
                        .font(.callout.monospaced().weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    HStack(spacing: 8) {
                        Text(versionSummary)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(component.selectedVersions.isEmpty ? .red : .secondary)
                            .lineLimit(1)
                        Text(moduleLabel)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                HStack(spacing: 4) {
                    if component.hasUnresolved {
                        pillBadge("Unresolved", color: .red)
                    }
                    if component.hasConflicts {
                        pillBadge("Conflict", color: .orange)
                    }
                }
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
        .accessibilityLabel(componentAccessibilityLabel(component, versionSummary: versionSummary, moduleLabel: moduleLabel))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func componentAccessibilityLabel(
        _ component: DependencyComponentSummary,
        versionSummary: String,
        moduleLabel: String
    ) -> String {
        var parts = [component.moduleID, "version \(versionSummary)", moduleLabel]
        if component.hasUnresolved { parts.append("unresolved") }
        if component.hasConflicts { parts.append("conflict") }
        return parts.joined(separator: ", ")
    }

    @ViewBuilder
    private var detailPanel: some View {
        if let component = model.selectedComponent {
            selectedComponentPanel(component)
        } else {
            RunPanel {
                Text("Select a dependency")
                    .font(.headline)
                Text("Choose a library on the left to inspect all dependency paths back to its requesting modules.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func selectedComponentPanel(_ component: DependencyComponentSummary) -> some View {
        let paths = model.displayedPaths(for: component)
        let grouped = Dictionary(grouping: paths, by: \.configurationPath)
        let sortedConfigs = grouped.keys.sorted()

        return VStack(alignment: .leading, spacing: 14) {
            RunPanel {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(component.moduleID)
                            .font(.headline.monospaced())
                            .textSelection(.enabled)
                        Text(versionsLine(for: component))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    Spacer()
                    HStack(spacing: 4) {
                        if component.hasUnresolved {
                            pillBadge("Unresolved", color: .red)
                        }
                        if component.hasConflicts {
                            pillBadge("Conflict", color: .orange)
                        }
                    }
                }

                if !component.selectionReasons.isEmpty {
                    HStack(spacing: 6) {
                        Text("Selection reasons")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ForEach(component.selectionReasons, id: \.self) { reason in
                            pillBadge(reason, color: .secondary)
                        }
                    }
                }

                Divider()

                HStack {
                    Text("All dependency paths (\(paths.count))")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    if paths.count < component.paths.count {
                        Text("Filtered from \(component.paths.count) total")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if component.pathsTruncated {
                    Text("Path listing capped at \(DependencyExplorerState.maxPathsPerConfiguration) simple paths per configuration.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                if sortedConfigs.isEmpty {
                    Text("No paths match the active filters for this component.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(sortedConfigs, id: \.self) { configPath in
                            configurationPathsSection(
                                configurationPath: configPath,
                                paths: grouped[configPath] ?? []
                            )
                        }
                    }
                }
            }
        }
    }

    private func configurationPathsSection(
        configurationPath: String,
        paths: [DependencyPath]
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(configurationPath)
                    .font(.caption.monospaced().weight(.semibold))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                Spacer()
                Text(paths.count == 1 ? "1 path" : "\(paths.count) paths")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 8) {
                ForEach(paths) { path in
                    pathCard(path)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
    }

    private func pathCard(_ path: DependencyPath) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                pillBadge(
                    path.isDirect ? "Direct" : "Transitive (depth \(path.depth))",
                    color: path.isDirect ? .accentColor : .teal
                )
                if path.isUnresolved {
                    pillBadge("Unresolved", color: .red)
                } else if path.hasConflict {
                    pillBadge("Conflict", color: .orange)
                }
                Spacer()
            }

            Text(path.formattedChain)
                .font(.caption.monospaced())
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

            if let finalStep = path.steps.last {
                HStack(spacing: 12) {
                    Text("Requested: \(finalStep.requested)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Text("Selected: \(finalStep.selected ?? "Unresolved")")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(finalStep.unresolved ? .red : .secondary)
                    if !finalStep.selectionReasons.isEmpty {
                        Text("Reasons: \(finalStep.selectionReasons.joined(separator: ", "))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .textSelection(.enabled)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
        .accessibilityElement(children: .combine)
    }

    private func versionsLine(for component: DependencyComponentSummary) -> String {
        let selected = component.selectedVersions.isEmpty
            ? "Unresolved"
            : component.selectedVersions.joined(separator: ", ")
        let requested = component.requestedVersions.isEmpty
            ? "None"
            : component.requestedVersions.joined(separator: ", ")
        return "Selected: \(selected) · Requested: \(requested)"
    }

    private func pillBadge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.16), in: Capsule())
            .foregroundStyle(color)
    }
}
