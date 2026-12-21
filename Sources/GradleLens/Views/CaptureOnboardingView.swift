import GradleLensCore
import SwiftUI

struct CaptureOnboardingView: View {
    var viewModel: AppViewModel
    @State private var trace = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Capture a Gradle run", systemImage: "terminal").font(.title2.bold())
            Text("Run this in Terminal from the project root. Replace build with your usual tasks. GradleLens never executes your project.")
            if let status = viewModel.captureStatus, status.installed && !status.matchesBundled {
                Label("Another helper is installed. Review it in Settings before using this command.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            if let launcher = CaptureScriptInstaller.launcherURL {
                let quoted = launcher.path.replacingOccurrences(of: "'", with: "'\\''")
                let command = "/bin/zsh -f '\(quoted)' " + (trace ? "--explain " : "") + "./gradlew build"
                Toggle("Trace project properties and build scripts", isOn: $trace)
                Text("Optional for this command. Records filtered -P names, script fingerprints, line numbers and literal rule references. Property values and source text stay out of the report. Use it for both runs.")
                    .font(.callout).foregroundStyle(.secondary)
                Text(command).font(.body.monospaced()).textSelection(.enabled).padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                Button("Copy command") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(command, forType: .string)
                }
            } else {
                Text("Bundled helper missing. Reinstall GradleLens or use HTML profiles.").foregroundStyle(.orange)
            }
            Text("The launcher measures client elapsed time and exit status. The helper saves task timing, results, reason categories, filtered input names, Gradle and JVM settings, and available Git refs in .gradle/gradlelens/runs. It does not copy terminal output. Tested with Gradle 9.7.0, 9.7.1 and 9.8.2.")
            Text("Open the project or return to GradleLens to import the results. Without the helper, ./gradlew --profile build provides a limited timing report.")
            if let last = viewModel.builds.first(where: { $0.context.reportSource?.isCurrentCapture == true }) {
                Label("Last capture · \(last.startedAt.formatted())", systemImage: "checkmark.circle").foregroundStyle(.secondary)
            }
            HStack {
                Button("Open project…") {
                    viewModel.dismissCaptureOnboarding()
                    Task { await viewModel.chooseProject() }
                }
                Spacer()
                Button("Done") { viewModel.dismissCaptureOnboarding() }.keyboardShortcut(.defaultAction)
            }
        }
        .fixedSize(horizontal: false, vertical: true).padding(24).frame(width: 540)
    }
}

struct CaptureSettingsView: View {
    @Bindable var viewModel: AppViewModel
    @State private var pending: AppViewModel.HelperAction?

    var body: some View {
        Form {
            Section("Automatic task capture") {
                Text("The helper loads in every build using this Gradle home, including IDE builds. Automatic reports are saved only for checked projects. Incompatible Gradle versions may fail. Test one run first.")
                Text("Saves task spans, results, reasons, Git refs and build settings in .gradle/gradlelens/runs. Use the launcher for final exit and client time.")
                Text("\(viewModel.projects.count) included · Change the list in Manage projects.").font(.callout.bold())
                if viewModel.reviewMode {
                    Text("Helper changes are disabled in review mode. Relaunch normally to manage capture.")
                } else if let status = viewModel.captureStatus {
                    Text(status.path).font(.caption.monospaced()).textSelection(.enabled)
                    if status.matchesBundled || status.legacy || status.interrupted {
                        if status.interrupted {
                            Text(status.conflict ?? "A previous helper install or update did not finish cleanly. Repair it before recording new builds.")
                                .foregroundStyle(.orange)
                        } else if status.legacy {
                            Text("An earlier GradleLens helper is installed. Update it before recording new builds.")
                                .foregroundStyle(.orange)
                        } else {
                            Label("Installed helper matches this app", systemImage: "checkmark.circle")
                        }
                        HStack {
                            Button(status.interrupted ? "Repair helper…" : status.legacy ? "Update helper…" : "Reinstall helper…") {
                                pending = status.legacy ? .update : .reinstall
                            }
                            Button("Move helper to Trash…") { pending = .remove }
                        }
                    } else if status.installed {
                        Text(status.conflict ?? "Unrecognized helper. Review it manually before using this version.")
                            .foregroundStyle(.orange)
                        Button("Reveal in Finder") { WorkspaceOpener.reveal(URL(filePath: status.path)) }
                    } else {
                        Button("Install for this Gradle home…") { pending = .install }
                    }
                }
            }
        }
        .confirmationDialog("Apply this change to every project in this Gradle home?",
                            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                            titleVisibility: .visible, presenting: pending) { action in
            Button(action.rawValue, role: action == .remove ? .destructive : nil) {
                viewModel.manageHelper(action)
            }
        } message: { action in
            if action == .update || action == .reinstall {
                Text("This replaces the recognized helper with the copy bundled in this app. Existing reports and history stay in place.")
            } else {
                Text("This affects future Gradle invocations. Existing reports and history stay in place.")
            }
        }
        .formStyle(.grouped)
        .onAppear { viewModel.refreshCaptureStatus() }
        .frame(width: 540, height: 420)
    }
}
