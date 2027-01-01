import AppKit
import Foundation
import ZMeterCore

@MainActor
extension Store {
    /// Captured process result from running `/usr/bin/osascript` off the main actor.
    struct TerminalCommandOutput: Equatable, Sendable {
        let exitCode: Int32
        let stderr: String
        let launchError: String?

        var succeeded: Bool {
            launchError == nil && exitCode == 0
        }

        init(exitCode: Int32, stderr: String = "", launchError: String? = nil) {
            self.exitCode = exitCode
            self.stderr = stderr
            self.launchError = launchError
        }
    }

    /// Inline recovery banner state surfaced when launching a command in macOS Terminal fails.
    struct TerminalLaunchNotice: Equatable, Sendable {
        let command: String
        let isAutomationDenied: Bool
        let message: String
        let copiedToClipboard: Bool
    }

    static let automationSettingsURLString =
        "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation"

    var terminalLaunchNotice: TerminalLaunchNotice? {
        get { settingsStore.terminalLaunchNotice }
        set { settingsStore.terminalLaunchNotice = newValue }
    }

    var terminalScriptRunner: @Sendable (String) -> TerminalCommandOutput {
        get { settingsStore.terminalScriptRunner }
        set { settingsStore.terminalScriptRunner = newValue }
    }

    var automationSettingsOpener: (URL) -> Bool {
        get { settingsStore.automationSettingsOpener }
        set { settingsStore.automationSettingsOpener = newValue }
    }

    var pasteboardCopier: ((String) -> Void)? {
        get { settingsStore.pasteboardCopier }
        set { settingsStore.pasteboardCopier = newValue }
    }

    func dismissTerminalLaunchNotice() {
        terminalLaunchNotice = nil
    }

    @discardableResult
    func openAutomationSettings() -> Bool {
        guard let url = URL(string: Self.automationSettingsURLString) else { return false }
        return automationSettingsOpener(url)
    }

    func executeRunInTerminal(_ command: String) {
        let script = Self.makeTerminalAppleScript(for: command)
        let runner = terminalScriptRunner
        utilityQueue.async { [weak self] in
            let output = runner(script)
            DispatchQueue.main.async {
                guard let self else { return }
                self.handleTerminalLaunchOutput(output, for: command)
            }
        }
    }

    func handleTerminalLaunchOutput(
        _ output: TerminalCommandOutput,
        for command: String,
        chinese: Bool = prefersChinese
    ) {
        if output.succeeded {
            if terminalLaunchNotice?.command == command {
                terminalLaunchNotice = nil
            }
            return
        }

        if let pasteboardCopier {
            pasteboardCopier(command)
        } else {
            copyToPasteboard(command)
        }

        let isAutomationDenied = Self.isAutomationPermissionDenied(stderr: output.stderr)
        let message = Self.terminalFailureMessage(isAutomationDenied: isAutomationDenied, chinese: chinese)
        terminalLaunchNotice = TerminalLaunchNotice(
            command: command,
            isAutomationDenied: isAutomationDenied,
            message: message,
            copiedToClipboard: true
        )

        let redactedDetail = ZMeterLogger.redact(output.launchError ?? output.stderr)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        ZMeterLogger.shared.warning(
            "Terminal launch failed; copied command to clipboard",
            category: "terminal",
            metadata: [
                "exitCode": "\(output.exitCode)",
                "automationDenied": isAutomationDenied ? "true" : "false",
                "detail": String(redactedDetail.prefix(160))
            ]
        )
    }

    nonisolated static func makeTerminalAppleScript(for command: String) -> String {
        let escaped = command
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return """
        tell application "Terminal"
            do script "\(escaped)"
            activate
        end tell
        """
    }

    nonisolated static func isAutomationPermissionDenied(stderr: String) -> Bool {
        let lower = stderr.lowercased()
        return lower.contains("-1743")
            || lower.contains("not authorized to send apple events")
            || lower.contains("not permitted")
            || lower.contains("automation")
    }

    nonisolated static func terminalFailureMessage(
        isAutomationDenied: Bool,
        chinese: Bool = prefersChinese
    ) -> String {
        if isAutomationDenied {
            return L("Automation permission denied. Command copied to clipboard.", chinese: chinese)
        }
        return L("Could not open Terminal. Command copied to clipboard.", chinese: chinese)
    }

    nonisolated static func defaultRunAppleScript(_ script: String) -> TerminalCommandOutput {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        let stderrPipe = Pipe()
        process.standardError = stderrPipe
        process.standardOutput = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            try? stderrPipe.fileHandleForReading.close()
            try? stderrPipe.fileHandleForWriting.close()
            return TerminalCommandOutput(exitCode: -1, stderr: "", launchError: error.localizedDescription)
        }

        try? stderrPipe.fileHandleForWriting.close()
        let stderrData = (try? BoundedPipeReader.readUpToLimit(
            from: stderrPipe.fileHandleForReading,
            maxBytes: 16 * 1024,
            drainOnLimit: true
        ).data) ?? Data()
        try? stderrPipe.fileHandleForReading.close()
        process.waitUntilExit()
        let stderrText = (String(bytes: stderrData, encoding: .utf8) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return TerminalCommandOutput(exitCode: process.terminationStatus, stderr: stderrText)
    }

    static func fallbackQuotaErrorMessage(
        from error: Error,
        chinese: Bool = prefersChinese
    ) -> String {
        if let directError = error as? DirectAPIBalanceError {
            return directError.localizedUserMessage(chinese: chinese)
        }
        return L("Quota check failed", chinese: chinese)
    }
}
