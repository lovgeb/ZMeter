import AppKit
import Foundation
import ZMeterCore

/// Focuses the originating terminal application (iTerm2, Ghostty, Terminal, Warp, or WezTerm)
/// and selects the matching tmux window/pane when `TMUX_PANE` is present.
struct TerminalFocusHelper {
    enum SupportedTerminal: String, Equatable, CaseIterable, Sendable {
        case iterm2
        case ghostty
        case terminal
        case warp
        case wezterm

        var bundleIdentifiers: [String] {
            switch self {
            case .iterm2:
                ["com.googlecode.iterm2"]
            case .ghostty:
                ["com.mitchellh.ghostty"]
            case .terminal:
                ["com.apple.Terminal"]
            case .warp:
                ["dev.warp.Warp-Stable", "dev.warp.Warp"]
            case .wezterm:
                ["com.github.wez.wezterm"]
            }
        }

        var applicationName: String {
            switch self {
            case .iterm2: "iTerm"
            case .ghostty: "Ghostty"
            case .terminal: "Terminal"
            case .warp: "Warp"
            case .wezterm: "WezTerm"
            }
        }

        static func resolve(from context: TerminalContext) -> SupportedTerminal? {
            if let raw = context.termProgram?.lowercased() {
                if raw.contains("iterm") { return .iterm2 }
                if raw.contains("ghostty") { return .ghostty }
                if raw.contains("apple_terminal") || raw == "terminal" { return .terminal }
                if raw.contains("warp") { return .warp }
                if raw.contains("wezterm") { return .wezterm }
            }
            if context.itermSessionID != nil {
                return .iterm2
            }
            return nil
        }
    }

    typealias CommandRunner = @Sendable (String, [String]) -> Bool
    typealias BundleActivator = @MainActor (String) -> Bool

    private let runCommand: CommandRunner
    private let activateBundle: BundleActivator

    init(
        runCommand: @escaping CommandRunner = TerminalFocusHelper.defaultRunCommand,
        activateBundle: @escaping BundleActivator = TerminalFocusHelper.defaultActivateBundle
    ) {
        self.runCommand = runCommand
        self.activateBundle = activateBundle
    }

    @MainActor
    @discardableResult
    func focus(_ context: TerminalContext) -> Bool {
        var didAction = false

        if let pane = Self.validatedTmuxPane(context.tmuxPane) {
            let socketPath = Self.tmuxSocketPath(from: context.tmux)
            var baseArgs: [String] = []
            if let socketPath {
                baseArgs = ["-S", socketPath]
            }
            let tmuxExecutable = Self.resolveTmuxExecutable()
            let selectedWindow = runCommand(tmuxExecutable, baseArgs + ["select-window", "-t", pane])
            let selectedPane = runCommand(tmuxExecutable, baseArgs + ["select-pane", "-t", pane])
            didAction = didAction || selectedWindow || selectedPane
        }

        guard let terminal = SupportedTerminal.resolve(from: context) else {
            return didAction
        }

        if terminal == .iterm2, let sessionID = context.itermSessionID {
            let normalizedID = Self.normalizedITermSessionID(sessionID)
            if !normalizedID.isEmpty, focusITermSession(uniqueID: normalizedID) {
                return true
            }
        }

        for bundleID in terminal.bundleIdentifiers where activateBundle(bundleID) {
            return true
        }

        return runCommand("/usr/bin/open", ["-a", terminal.applicationName]) || didAction
    }

    static func validatedTmuxPane(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("%"), trimmed.count > 1, trimmed.dropFirst().allSatisfy(\.isNumber) else {
            return nil
        }
        return trimmed
    }

    static func tmuxSocketPath(from rawTmux: String?) -> String? {
        guard let rawTmux else { return nil }
        let trimmed = rawTmux.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let socket = trimmed.split(separator: ",", maxSplits: 1).first.map(String.init) ?? ""
        return socket.hasPrefix("/") ? socket : nil
    }

    static func normalizedITermSessionID(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let colonIndex = trimmed.firstIndex(of: ":") {
            return String(trimmed[trimmed.index(after: colonIndex)...])
        }
        return trimmed
    }

    private func focusITermSession(uniqueID: String) -> Bool {
        let script = """
        on run argv
            set targetID to item 1 of argv
            tell application "iTerm2"
                activate
                repeat with w in windows
                    repeat with t in tabs of w
                        repeat with s in sessions of t
                            if (unique id of s as text) is equal to targetID then
                                select t
                                select s
                                select w
                                return "ok"
                            end if
                        end repeat
                    end repeat
                end repeat
            end tell
        end run
        """
        return runCommand("/usr/bin/osascript", ["-e", script, uniqueID])
    }

    private static func resolveTmuxExecutable() -> String {
        let candidates = ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux"]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return "/usr/bin/env"
    }

    private nonisolated static func defaultRunCommand(_ executablePath: String, _ arguments: [String]) -> Bool {
        let process = Process()
        if executablePath == "/usr/bin/env" {
            process.executableURL = URL(filePath: "/usr/bin/env")
            process.arguments = ["tmux"] + arguments
        } else {
            process.executableURL = URL(filePath: executablePath)
            process.arguments = arguments
        }
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }

    @MainActor
    private static func defaultActivateBundle(_ bundleID: String) -> Bool {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        if let app = running.first {
            return app.activate(options: [.activateIgnoringOtherApps])
        }
        if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: appURL, configuration: config, completionHandler: nil)
            return true
        }
        return false
    }
}
