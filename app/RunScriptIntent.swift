import AppIntents
import OSLog
import SwiftUI
import UIKit

@available(iOS 27.0, *)
struct ISHShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: RunScriptIntent(),
            phrases: ["Run a script in \(.applicationName)"],
            shortTitle: "Run Script",
            systemImageName: "terminal"
        )
    }
}

// UIKit entry points for the app target. Opening the Shortcuts page never
// supplies a script or skips the intent's review.
@available(iOS 27.0, *)
@MainActor @objc(ISHShortcutUI) final class ISHShortcutUI: NSObject {
    @objc static func refresh() {
        ISHShortcuts.updateAppShortcutParameters()
        // Record only app metadata. Scripts and their output stay out of the log.
        let bundle = Bundle.main
        let log = Logger(subsystem: bundle.bundleIdentifier ?? "iSH", category: "Shortcuts")
        let metadata = bundle.url(forResource: "extract", withExtension: "actionsdata",
                                  subdirectory: "Metadata.appintents") != nil
        log.notice("Requested refresh for \(ISHShortcuts.appShortcuts.count) shortcut(s), metadata present: \(metadata)")
    }

    @objc static func settingsHeader() -> UIView {
        refresh()
        let button = ShortcutsUIButton(style: .automatic)
        let size = button.sizeThatFits(CGSize(width: 320, height: 64))
        let header = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: max(44, size.height) + 16))
        button.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(button)
        NSLayoutConstraint.activate([
            button.centerXAnchor.constraint(equalTo: header.centerXAnchor),
            button.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            button.widthAnchor.constraint(lessThanOrEqualTo: header.widthAnchor, constant: -24),
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        ])
        return header
    }
}

@available(iOS 27.0, *)
struct RunScriptIntent: AppIntent {
    static let title: LocalizedStringResource = "Run Script in iSH"
    static let description = IntentDescription(
        "Review and run a shell script in your current iSH filesystem. Returns standard output and errors as text. Scripts have 20 seconds and 64 KiB of output.",
        categoryName: "Scripting", searchKeywords: ["iSH", "script", "shell", "command", "terminal"]
    )
    // Only the main application owns the running guest and its terminals.
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }
    static var supportedModes: IntentModes { .background }

    @Parameter(title: "Script", description: "Noninteractive shell script, up to 4,096 UTF-8 bytes.",
               inputOptions: String.IntentInputOptions(capitalizationType: .none, multiline: true, autocorrect: false,
                                                       smartQuotes: false, smartDashes: false))
    var script: String

    @Parameter(title: "Use Main Shell",
               description: "Use the last active Alpine login shell only at a fresh, empty prompt. Directory and environment changes persist.",
               default: false)
    var useMainShell: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Run \(\.$script) in iSH") {
            \.$useMainShell
        }
    }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> {
        guard !systemContext.isVoiceOnly else {
            throw ScriptError("Run this shortcut on screen to review the script.")
        }
        let review = try ScriptReview(script)
        let mainShell = useMainShell
        let run = ISHScriptRun()
        if mainShell && !run.useMainShell() {
            throw ScriptError("Open iSH and leave the default Alpine shell at a fresh, empty prompt.")
        }
        let result = try await review.run { text in
            // Unconditional, even for trusted sources or repeat invocations.
            try await requestConfirmation(
                actionName: .custom(acceptLabel: "Run once", acceptAlternatives: [],
                                    denyLabel: "Cancel", denyAlternatives: [], destructive: true),
                dialog: mainShell ? "Run as root in your current iSH shell? Changes persist." :
                    "Run as root in a new iSH shell?"
            ) {
                ScriptPreview(script: text, mainShell: mainShell)
            }
        } execute: { bytes in
            try await Self.execute(bytes, run: run)
        }
        return .result(value: result)
    }

    @MainActor private static func execute(_ script: Data, run: ISHScriptRun) async throws -> String {
        try Task.checkCancellation()
        let app = UIApplication.shared
        let background = app.beginBackgroundTask(withName: "Run Script in iSH") {
            run.cancel()
        }
        defer {
            if background != .invalid { app.endBackgroundTask(background) }
        }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                run.startScript(script) { data, status, failure in
                    if let failure {
                        continuation.resume(throwing: ScriptError(failure))
                        return
                    }
                    let output = String(decoding: data, as: UTF8.self)
                    if status == 0 {
                        continuation.resume(returning: output)
                    } else {
                        let signal = status & 0x7f
                        let reason = signal == 0 ? "Script exited with status \(status >> 8)." :
                            "Script stopped by signal \(signal)."
                        continuation.resume(throwing: ScriptError(reason + (output.isEmpty ? "" : "\n" + output)))
                    }
                }
            }
        } onCancel: {
            run.cancel()
        }
    }
}

private struct ScriptPreview: View {
    let script: String
    let mainShell: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(mainShell ? "iSH · Main Shell" : "iSH · New /bin/sh in /", systemImage: "terminal")
                .font(.subheadline.bold())
            if mainShell {
                Text("Directory and variable changes persist. Running exit can close this shell.")
                    .font(.footnote.bold())
            }
            Text("This can change your Linux files and send data over the network. The shortcut receives the output.")
                .font(.footnote)
            Text(verbatim: script)
                .font(.system(.callout, design: .monospaced))
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
                .environment(\.layoutDirection, .leftToRight)
            Text("End of script · \(script.utf8.count) bytes")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        // On a folded Duo, the system renders the snippet at the screen
        // width and crops it to a narrower confirmation card. Keep the
        // script and its end marker inside the center of that card.
        .frame(maxWidth: 288, alignment: .leading)
        .padding()
        .frame(maxWidth: .infinity, alignment: .center)
    }
}
