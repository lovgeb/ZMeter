import AppKit
import Darwin
import Foundation
import ZMeterCore

/// Focuses the originating terminal application (iTerm2, Ghostty, Terminal, Warp, or WezTerm)
/// and selects the matching tmux window/pane when `TMUX_PANE` is present.
struct TerminalFocusHelper: Sendable {
    static let defaultCommandTimeoutSeconds: TimeInterval = 3
    private static let subprocessQueue = DispatchQueue(
        label: "com.zmeter.terminal-focus.subprocess",
        qos: .userInitiated,
        attributes: .concurrent
    )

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
    typealias BundleActivator = @MainActor @Sendable (String) -> Bool
    typealias SocketValidator = @Sendable (String, uid_t) -> Bool

    private let runCommand: CommandRunner
    private let activateBundle: BundleActivator
    private let socketValidator: SocketValidator
    private let environment: [String: String]
    private let uid: uid_t

    init(
        runCommand: @escaping CommandRunner = TerminalFocusHelper.defaultRunCommand,
        activateBundle: @escaping BundleActivator = TerminalFocusHelper.defaultActivateBundle,
        socketValidator: @escaping SocketValidator = TerminalFocusHelper.isOwnedUnixSocket,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        uid: uid_t = Darwin.getuid()
    ) {
        self.runCommand = runCommand
        self.activateBundle = activateBundle
        self.socketValidator = socketValidator
        self.environment = environment
        self.uid = uid
    }

    /// Runs subprocesses (`tmux`, `osascript`, `open`) off `@MainActor` with a bounded
    /// timeout while activating application bundles on `@MainActor`.
    @discardableResult
    func focus(_ context: TerminalContext) async -> Bool {
        var didAction = false

        if let pane = Self.validatedTmuxPane(context.tmuxPane) {
            let socketPath = Self.tmuxSocketPath(
                from: context.tmux,
                environment: environment,
                uid: uid,
                socketValidator: socketValidator
            )
            var baseArgs: [String] = []
            if let socketPath {
                baseArgs = ["-S", socketPath]
            }
            let tmuxExecutable = Self.resolveTmuxExecutable()
            let runner = runCommand
            let tmuxSucceeded = await Self.runSubprocess {
                let selectedWindow = runner(tmuxExecutable, baseArgs + ["select-window", "-t", pane])
                let selectedPane = runner(tmuxExecutable, baseArgs + ["select-pane", "-t", pane])
                return selectedWindow || selectedPane
            }
            didAction = didAction || tmuxSucceeded
        }

        guard let terminal = SupportedTerminal.resolve(from: context) else {
            return didAction
        }

        if terminal == .iterm2, let sessionID = context.itermSessionID {
            let normalizedID = Self.normalizedITermSessionID(sessionID)
            if !normalizedID.isEmpty, await focusITermSession(uniqueID: normalizedID) {
                return true
            }
        }

        let activator = activateBundle
        let activated = await MainActor.run {
            for bundleID in terminal.bundleIdentifiers where activator(bundleID) {
                return true
            }
            return false
        }
        if activated {
            return true
        }

        let runner = runCommand
        let appName = terminal.applicationName
        let opened = await Self.runSubprocess {
            runner("/usr/bin/open", ["-a", appName])
        }
        return opened || didAction
    }
}

extension TerminalFocusHelper {
    static func validatedTmuxPane(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("%"), trimmed.count > 1, trimmed.dropFirst().allSatisfy(\.isNumber) else {
            return nil
        }
        return trimmed
    }

    /// Validates a `TMUX` socket path so only sockets owned by `uid` inside
    /// `/tmp/tmux-<uid>/`, `/private/tmp/tmux-<uid>/`, or `$TMUX_TMPDIR/tmux-<uid>/` are accepted.
    static func tmuxSocketPath(
        from rawTmux: String?,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        uid: uid_t = Darwin.getuid(),
        socketValidator: SocketValidator = TerminalFocusHelper.isOwnedUnixSocket
    ) -> String? {
        guard let rawTmux else { return nil }
        let trimmed = rawTmux.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\0") else { return nil }
        let socket = trimmed.split(separator: ",", maxSplits: 1).first.map(String.init) ?? ""
        guard socket.hasPrefix("/"), !socket.hasSuffix("/") else { return nil }
        let rawComponents = socket.split(separator: "/")
        guard !rawComponents.contains(".."), !rawComponents.contains(".") else { return nil }

        let standardizedURL = URL(filePath: socket).standardizedFileURL
        let fileName = standardizedURL.lastPathComponent
        guard !fileName.isEmpty, fileName != "/", fileName != ".", fileName != ".." else { return nil }

        let parentPath = normalizeDirectoryPath(
            standardizedURL.deletingLastPathComponent().path(percentEncoded: false)
        )
        let allowedParents = allowedTmuxDirectories(environment: environment, uid: uid)
        guard allowedParents.contains(parentPath) else { return nil }

        let standardizedPath = standardizedURL.path(percentEncoded: false)
        guard socketValidator(standardizedPath, uid) else { return nil }
        return standardizedPath
    }

    static func allowedTmuxDirectories(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        uid: uid_t = Darwin.getuid()
    ) -> Set<String> {
        let dirName = "tmux-\(uid)"
        var allowed: Set = [
            "/tmp/\(dirName)",
            "/private/tmp/\(dirName)"
        ]
        if let rawTmpDir = environment["TMUX_TMPDIR"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawTmpDir.isEmpty,
           rawTmpDir.hasPrefix("/"),
           !rawTmpDir.contains("\0")
        {
            let base = URL(filePath: rawTmpDir).standardizedFileURL
            let candidate = base.appending(component: dirName, directoryHint: .isDirectory)
            allowed.insert(normalizeDirectoryPath(candidate.path(percentEncoded: false)))
            let resolved = candidate.resolvingSymlinksInPath().path(percentEncoded: false)
            allowed.insert(normalizeDirectoryPath(resolved))
        }
        return allowed
    }

    private static func normalizeDirectoryPath(_ path: String) -> String {
        var result = path
        while result.count > 1, result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }

    static func isOwnedUnixSocket(path: String, uid: uid_t) -> Bool {
        var fileStat = stat()
        guard Darwin.lstat(path, &fileStat) == 0 else { return false }
        let isSocket = (fileStat.st_mode & S_IFMT) == S_IFSOCK
        return isSocket && fileStat.st_uid == uid
    }

    static func normalizedITermSessionID(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let colonIndex = trimmed.firstIndex(of: ":") {
            return String(trimmed[trimmed.index(after: colonIndex)...])
        }
        return trimmed
    }

    private func focusITermSession(uniqueID: String) async -> Bool {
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
        let runner = runCommand
        return await Self.runSubprocess {
            runner("/usr/bin/osascript", ["-e", script, uniqueID])
        }
    }

    private static func runSubprocess<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            subprocessQueue.async {
                continuation.resume(returning: work())
            }
        }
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
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        let exitSemaphore = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            exitSemaphore.signal()
        }
        do {
            try process.run()
        } catch {
            return false
        }
        let pid = process.processIdentifier
        if pid > 0 {
            _ = Darwin.setpgid(pid, pid)
        }

        let waitResult = exitSemaphore.wait(timeout: .now() + defaultCommandTimeoutSeconds)
        if waitResult == .timedOut {
            terminateProcessOrGroup(process: process, pid: pid, signal: SIGTERM)
            if exitSemaphore.wait(timeout: .now() + 0.25) == .timedOut {
                terminateProcessOrGroup(process: process, pid: pid, signal: SIGKILL)
            }
            return false
        }
        return process.terminationStatus == 0
    }

    private nonisolated static func terminateProcessOrGroup(process: Process, pid: pid_t, signal: Int32) {
        if pid > 0, Darwin.getpgid(pid) == pid {
            Darwin.kill(-pid, signal)
        } else if signal == SIGTERM {
            process.terminate()
        } else if pid > 0 {
            Darwin.kill(pid, signal)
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
