import AppKit
import GradleLensCore
import SwiftUI

struct SourceLocationButton: View {
    let location: SourceLocation
    let projectRoot: URL?
    var preferredIDE: SupportedIDE = .systemDefault

    private let navigator = SourceNavigator()

    @State private var verification: SourceVerificationResult?
    @State private var copied = false
    @State private var launchError: String?
    @State private var resetCopyTask: Task<Void, Never>?

    var body: some View {
        Group {
            if let projectRoot {
                let current = verification ?? navigator.verify(location, in: projectRoot)
                switch current {
                case .verified(let target):
                    verifiedView(target, projectRoot: projectRoot)
                case .fallback(let locationText, let reason):
                    fallbackView(locationText: locationText, explanation: reason.explanation)
                }
            } else {
                fallbackView(
                    locationText: location.displayText,
                    explanation: "Project root is unavailable, so this location cannot be verified."
                )
            }
        }
        .task(id: verificationKey) {
            launchError = nil
            verification = projectRoot.map { navigator.verify(location, in: $0) }
        }
        .onDisappear {
            resetCopyTask?.cancel()
        }
    }

    private var verificationKey: String {
        "\(projectRoot?.path ?? "")|\(location.relativePath)|\(location.line ?? -1)|\(location.column ?? -1)|\(location.contentSHA256 ?? "")"
    }

    @ViewBuilder
    private func verifiedView(_ target: VerifiedSourceTarget, projectRoot: URL) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Button {
                    openVerifiedTarget(in: projectRoot)
                } label: {
                    Label("Open \(target.location.displayText)", systemImage: "arrow.up.forward.square")
                        .font(.callout.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .buttonStyle(.link)
                .help(target.fingerprintVerified
                    ? "Verified file and fingerprint. Opens in \(preferredIDE.rawValue)."
                    : "Verified file path and line. Opens in \(preferredIDE.rawValue).")
                .accessibilityLabel("Open \(target.location.displayText) in \(preferredIDE.rawValue)")

                copyButton(for: target.location.displayText)
            }

            if let launchError {
                Text(launchError)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func fallbackView(locationText: String, explanation: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(locationText)
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .accessibilityLabel("Source location \(locationText)")

                copyButton(for: locationText, prominentLabel: true)
            }

            Label(explanation, systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func copyButton(for text: String, prominentLabel: Bool = false) -> some View {
        Button {
            copyToPasteboard(text)
        } label: {
            if prominentLabel {
                Label(copied ? "Copied" : "Copy location", systemImage: copied ? "checkmark" : "doc.on.doc")
                    .font(.caption)
            } else {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.caption)
            }
        }
        .buttonStyle(.borderless)
        .help(copied ? "Copied location text" : "Copy location text")
        .accessibilityLabel(copied ? "Copied \(text)" : "Copy location \(text)")
    }

    private func openVerifiedTarget(in projectRoot: URL) {
        launchError = nil
        // Re-verify immediately before launching in case the file changed since rendering.
        let latest = navigator.verify(location, in: projectRoot)
        verification = latest

        guard case .verified(let target) = latest else {
            return
        }

        let invocation = navigator.invocation(for: target, preferredIDE: preferredIDE)
        guard FileManager.default.isExecutableFile(atPath: invocation.executablePath) else {
            if !NSWorkspace.shared.open(target.resolvedURL) {
                launchError = "Could not launch an editor for this file. Copy the location to open it manually."
            }
            return
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: invocation.executablePath)
        process.arguments = invocation.arguments
        do {
            try process.run()
        } catch {
            if !NSWorkspace.shared.open(target.resolvedURL) {
                launchError = "Could not launch \(invocation.ide.rawValue). Copy the location to open it manually."
            }
        }
    }

    private func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = true
        resetCopyTask?.cancel()
        resetCopyTask = Task {
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled {
                copied = false
            }
        }
    }
}
