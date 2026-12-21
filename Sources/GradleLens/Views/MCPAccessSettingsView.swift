import GradleLensCore
import Observation
import SwiftUI

@Observable
final class MCPAccessSettingsModel {
    var policy: MCPAccessPolicy
    var availableProjects: [GradleProject]
    var showRevokeConfirmation = false
    var statusMessage: String?

    init(
        policy: MCPAccessPolicy = .defaultOff,
        availableProjects: [GradleProject] = []
    ) {
        self.policy = policy
        self.availableProjects = availableProjects
    }

    var disclosure: MCPClientDisclosure {
        policy.clientDisclosure
    }

    var statusLabel: String {
        if policy.revoked { return "Revoked" }
        return policy.enabled ? "Enabled" : "Off"
    }

    func setEnabled(_ enabled: Bool) {
        if enabled {
            policy.enabled = true
            policy.revoked = false
            statusMessage = policy.allowedProjectIDs.isEmpty
                ? "Local MCP access is enabled, but no projects are selected yet. Unselected projects remain denied."
                : "Local read-only MCP access enabled for \(policy.allowedProjectIDs.count) selected project(s)."
        } else {
            policy.enabled = false
            policy.tokenGeneration += 1
            statusMessage = "Local MCP access disabled. Existing client sessions were invalidated."
        }
    }

    func isProjectAllowed(_ projectID: String) -> Bool {
        policy.allowedProjectIDs.contains(projectID)
    }

    func setProject(_ projectID: String, allowed: Bool) {
        if allowed {
            policy.allowedProjectIDs.insert(projectID)
        } else {
            policy.allowedProjectIDs.remove(projectID)
        }
    }

    func revokeAccess() {
        policy.revoke()
        statusMessage = "Local MCP access revoked. All client sessions were invalidated and project selections were cleared."
    }
}

struct MCPAccessSettingsView: View {
    @Bindable var model: MCPAccessSettingsModel
    var onPolicyChange: ((MCPAccessPolicy) async -> Void)?
    var onRevoke: (() async -> Void)?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                headerSection
                accessTogglePanel
                projectScopePanel
                disclosurePanel
                revocationPanel
            }
            .padding(20)
        }
        .frame(minWidth: 540, minHeight: 560)
        .confirmationDialog(
            "Revoke local MCP access?",
            isPresented: $model.showRevokeConfirmation,
            titleVisibility: .visible
        ) {
            Button("Revoke access", role: .destructive) {
                revoke()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This immediately turns off local MCP access, clears all selected projects, and invalidates any previously issued client session token.")
        }
    }

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text("Local MCP access")
                    .font(.title2.bold())
                statusBadge
            }
            Text("Optional, read-only local integration prototype. GradleLens works completely offline with this disabled. No network socket or server is opened.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var statusBadge: some View {
        let color: Color = if model.policy.revoked {
            .red
        } else if model.policy.enabled {
            .green
        } else {
            .secondary
        }
        return Text(model.statusLabel)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.14), in: Capsule())
            .foregroundStyle(color)
            .accessibilityLabel("Local MCP status: \(model.statusLabel)")
    }

    private var accessTogglePanel: some View {
        RunPanel {
            Toggle(
                "Enable local read-only MCP access",
                isOn: Binding(
                    get: { model.policy.isActive },
                    set: { newValue in
                        model.setEnabled(newValue)
                        notifyPolicyChange()
                    }
                )
            )
            .accessibilityHint("Off by default. Allows explicitly selected projects to be queried locally in read-only mode.")

            LabeledContent("Mode", value: "Read-only")
                .font(.subheadline)
            LabeledContent("Private diagnostics", value: "Always excluded")
                .font(.subheadline)
            LabeledContent("Session generation", value: "\(model.policy.tokenGeneration)")
                .font(.subheadline.monospacedDigit())

            Text(model.disclosure.transportNote)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var projectScopePanel: some View {
        RunPanel {
            HStack {
                Text("Allowed projects")
                    .font(.headline)
                Spacer()
                Text("\(model.policy.allowedProjectIDs.count) selected")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Text("Only checked projects can be queried. Unlisted projects and cross-project run IDs are always denied without revealing whether runs exist.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if model.availableProjects.isEmpty {
                Text("No projects are available yet. Open or add a project in GradleLens before granting local MCP scope.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(model.availableProjects) { project in
                        Toggle(
                            isOn: Binding(
                                get: { model.isProjectAllowed(project.id) },
                                set: { allowed in
                                    model.setProject(project.id, allowed: allowed)
                                    notifyPolicyChange()
                                }
                            )
                        ) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(project.name)
                                    .font(.body)
                                Text(project.rootPath)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                        .accessibilityLabel("Allow MCP access for \(project.name)")
                        .accessibilityValue(model.isProjectAllowed(project.id) ? "Allowed" : "Denied")
                    }
                }
            }
        }
    }

    private var disclosurePanel: some View {
        let disclosure = model.disclosure
        return VStack(alignment: .leading, spacing: 12) {
            RunPanel {
                Label("What connected clients can receive", systemImage: "checkmark.circle")
                    .font(.headline)
                ForEach(disclosure.allowedSummary, id: \.self) { line in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "circle.fill")
                            .font(.system(size: 5))
                            .foregroundStyle(.secondary)
                            .padding(.top, 6)
                            .accessibilityHidden(true)
                        Text(line)
                            .font(.subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            RunPanel {
                Label("Excluded by design", systemImage: "lock.shield")
                    .font(.headline)
                ForEach(disclosure.excludedSummary, id: \.self) { line in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "minus.circle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.top, 2)
                            .accessibilityHidden(true)
                        Text(line)
                            .font(.subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private var revocationPanel: some View {
        RunPanel {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Revoke client access")
                        .font(.headline)
                    Text("Immediately disables local MCP, clears every selected project, and invalidates existing session tokens.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("Revoke access", role: .destructive) {
                    model.showRevokeConfirmation = true
                }
                .accessibilityHint("Immediately disables local MCP access, clears project scope, and invalidates active sessions.")
            }

            if let statusMessage = model.statusMessage {
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func notifyPolicyChange() {
        guard let onPolicyChange else { return }
        let snapshot = model.policy
        Task {
            await onPolicyChange(snapshot)
        }
    }

    private func revoke() {
        model.revokeAccess()
        guard let onRevoke else { return }
        Task {
            await onRevoke()
        }
    }
}
