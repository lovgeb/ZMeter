import Foundation

public struct ClaudeCodeHooksStatus: Equatable, Sendable {
    public let isInstalled: Bool
    public let installedPort: Int?
    public let settingsPath: String

    public init(isInstalled: Bool, installedPort: Int?, settingsPath: String) {
        self.isInstalled = isInstalled
        self.installedPort = installedPort
        self.settingsPath = settingsPath
    }
}

public struct ClaudeCodeHooksInstallResult: Equatable, Sendable {
    public let settingsPath: String
    public let backupPath: String?
    public let port: Int
    public let registeredEventCount: Int

    public init(settingsPath: String, backupPath: String?, port: Int, registeredEventCount: Int) {
        self.settingsPath = settingsPath
        self.backupPath = backupPath
        self.port = port
        self.registeredEventCount = registeredEventCount
    }
}

public struct ClaudeCodeHooksRemoveResult: Equatable, Sendable {
    public let settingsPath: String
    public let backupPath: String?
    public let removedEntryCount: Int

    public init(settingsPath: String, backupPath: String?, removedEntryCount: Int) {
        self.settingsPath = settingsPath
        self.backupPath = backupPath
        self.removedEntryCount = removedEntryCount
    }
}

/// Non-destructively installs or removes ZMeter's Claude Code session hooks in
/// `~/.claude/settings.json` using the `__zmeter_hook` marker while preserving
/// all unrelated keys and third-party hook entries.
public enum ClaudeCodeHookInstaller {
    public static let markerKey = "__zmeter_hook"
    public static let loopbackHost = "127.0.0.1"
    public static let curlTimeoutSeconds = "1.5"

    public struct HookRegistration: Equatable, Sendable {
        public let eventName: String
        public let matcher: String?

        public init(eventName: String, matcher: String? = nil) {
            self.eventName = eventName
            self.matcher = matcher
        }
    }

    public static let registrations: [HookRegistration] = [
        HookRegistration(eventName: "SessionStart"),
        HookRegistration(eventName: "SessionEnd"),
        HookRegistration(eventName: "UserPromptSubmit"),
        HookRegistration(eventName: "Stop"),
        HookRegistration(eventName: "StopFailure"),
        HookRegistration(eventName: "TaskCompleted"),
        HookRegistration(eventName: "PreToolUse", matcher: ClaudeCodeHookPayload.askUserQuestionToolName),
        HookRegistration(eventName: "PostToolUse", matcher: ClaudeCodeHookPayload.askUserQuestionToolName)
    ]

    public static var defaultSettingsURL: URL {
        ClaudeCodeSettingsInstaller.defaultSettingsURL
    }

    public static func hookCommand(eventName: String, port: Int) -> String {
        let safePort = QuotaDisplaySettings.sanitizeClaudeHooksPort(port)
        let endpoint = "http://\(loopbackHost):\(safePort)/hook"
        return [
            "curl -sS -m \(curlTimeoutSeconds) -X POST",
            "-H 'Content-Type: application/json'",
            "-H \"X-ZMeter-Event: \(eventName)\"",
            "-H \"X-ZMeter-Term-Program: ${TERM_PROGRAM:-}\"",
            "-H \"X-ZMeter-ITerm-Session-Id: ${ITERM_SESSION_ID:-}\"",
            "-H \"X-ZMeter-Tmux: ${TMUX:-}\"",
            "-H \"X-ZMeter-Tmux-Pane: ${TMUX_PANE:-}\"",
            "-H \"X-ZMeter-Pid: $PPID\"",
            "--data-binary @-",
            "\(endpoint) >/dev/null 2>&1 || true"
        ].joined(separator: " ")
    }

    public static func status(
        settingsURL: URL = defaultSettingsURL,
        fileManager: FileManager = .default
    ) -> ClaudeCodeHooksStatus {
        let path = settingsURL.path(percentEncoded: false)
        let uninstalled = ClaudeCodeHooksStatus(isInstalled: false, installedPort: nil, settingsPath: path)
        guard fileManager.fileExists(atPath: path), let data = try? Data(contentsOf: settingsURL),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hooks = root["hooks"] as? [String: Any] else { return uninstalled }

        var foundCount = 0
        var detectedPort: Int?
        for registration in registrations {
            guard let entries = hooks[registration.eventName] as? [[String: Any]],
                  let matched = entries.first(where: { isZMeterEntry($0) }) else { continue }
            foundCount += 1
            if detectedPort == nil {
                detectedPort = extractPort(from: matched)
            }
        }

        return ClaudeCodeHooksStatus(
            isInstalled: foundCount == registrations.count,
            installedPort: detectedPort,
            settingsPath: path
        )
    }

    public static func install(
        port: Int = QuotaDisplaySettings.defaultClaudeHooksPort,
        settingsURL: URL = defaultSettingsURL,
        now: Date = Date(),
        fileManager: FileManager = .default
    ) throws -> ClaudeCodeHooksInstallResult {
        let path = settingsURL.path(percentEncoded: false)
        let safePort = QuotaDisplaySettings.sanitizeClaudeHooksPort(port)

        var root: [String: Any] = [:]
        var backupPath: String?
        if fileManager.fileExists(atPath: path) {
            let existingData = try readData(at: settingsURL, path: path)
            root = try parseJSONObject(from: existingData, path: path)
            backupPath = try writeBackup(existingData, beside: settingsURL, now: now, fileManager: fileManager)
        }

        var hooks = (root["hooks"] as? [String: Any]) ?? [:]
        for registration in registrations {
            let existingEntries = (hooks[registration.eventName] as? [Any]) ?? []
            var preserved = existingEntries.filter { !isZMeterEntry($0) }
            preserved.append(makeEntry(for: registration, port: safePort))
            hooks[registration.eventName] = preserved
        }

        root["hooks"] = hooks
        try writeJSONObject(root, to: settingsURL, fileManager: fileManager)
        return ClaudeCodeHooksInstallResult(
            settingsPath: path,
            backupPath: backupPath,
            port: safePort,
            registeredEventCount: registrations.count
        )
    }

    public static func remove(
        settingsURL: URL = defaultSettingsURL,
        now: Date = Date(),
        fileManager: FileManager = .default
    ) throws -> ClaudeCodeHooksRemoveResult {
        let path = settingsURL.path(percentEncoded: false)
        guard fileManager.fileExists(atPath: path) else {
            return ClaudeCodeHooksRemoveResult(settingsPath: path, backupPath: nil, removedEntryCount: 0)
        }

        let existingData = try readData(at: settingsURL, path: path)
        var root = try parseJSONObject(from: existingData, path: path)
        guard var hooks = root["hooks"] as? [String: Any] else {
            return ClaudeCodeHooksRemoveResult(settingsPath: path, backupPath: nil, removedEntryCount: 0)
        }

        var removedCount = 0
        for (eventName, rawValue) in hooks {
            guard let entries = rawValue as? [Any] else { continue }
            let filtered = entries.filter { !isZMeterEntry($0) }
            let delta = entries.count - filtered.count
            if delta > 0 {
                removedCount += delta
                if filtered.isEmpty {
                    hooks.removeValue(forKey: eventName)
                } else {
                    hooks[eventName] = filtered
                }
            }
        }

        guard removedCount > 0 else {
            return ClaudeCodeHooksRemoveResult(settingsPath: path, backupPath: nil, removedEntryCount: 0)
        }

        let backupPath = try writeBackup(existingData, beside: settingsURL, now: now, fileManager: fileManager)
        if hooks.isEmpty {
            root.removeValue(forKey: "hooks")
        } else {
            root["hooks"] = hooks
        }
        try writeJSONObject(root, to: settingsURL, fileManager: fileManager)
        return ClaudeCodeHooksRemoveResult(
            settingsPath: path,
            backupPath: backupPath,
            removedEntryCount: removedCount
        )
    }

    private static func makeEntry(for registration: HookRegistration, port: Int) -> [String: Any] {
        var entry: [String: Any] = [
            markerKey: true,
            "hooks": [
                [
                    "type": "command",
                    "command": hookCommand(eventName: registration.eventName, port: port)
                ]
            ]
        ]
        if let matcher = registration.matcher {
            entry["matcher"] = matcher
        }
        return entry
    }

    private static func isZMeterEntry(_ raw: Any) -> Bool {
        guard let dict = raw as? [String: Any] else { return false }
        return (dict[markerKey] as? Bool) == true
    }

    private static func extractPort(from entry: [String: Any]) -> Int? {
        guard let hookList = entry["hooks"] as? [[String: Any]] else { return nil }
        let prefix = "http://\(loopbackHost):"
        for item in hookList {
            guard let command = item["command"] as? String, let range = command.range(of: prefix) else { continue }
            let afterPrefix = command[range.upperBound...]
            let digits = afterPrefix.prefix { $0.isNumber }
            if let port = Int(digits), port >= 1024, port <= 65535 {
                return port
            }
        }
        return nil
    }

    private static func readData(at url: URL, path: String) throws -> Data {
        do {
            return try Data(contentsOf: url)
        } catch {
            throw ClaudeCodeInstallError.ioFailed(path: path, reason: error.localizedDescription)
        }
    }

    private static func parseJSONObject(from data: Data, path: String) throws -> [String: Any] {
        guard let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ClaudeCodeInstallError.invalidJSON(path: path)
        }
        return parsed
    }

    private static func writeBackup(
        _ data: Data,
        beside settingsURL: URL,
        now: Date,
        fileManager: FileManager
    ) throws -> String {
        let dir = settingsURL.deletingLastPathComponent()
        let baseName = settingsURL.lastPathComponent
        let stamp = backupTimestamp(for: now)
        var candidate = dir.appending(component: "\(baseName).bak.\(stamp)", directoryHint: .notDirectory)
        var suffix = 1
        while fileManager.fileExists(atPath: candidate.path(percentEncoded: false)) {
            candidate = dir.appending(component: "\(baseName).bak.\(stamp)-\(suffix)", directoryHint: .notDirectory)
            suffix += 1
        }
        do {
            try data.write(to: candidate, options: .atomic)
            return candidate.path(percentEncoded: false)
        } catch {
            throw ClaudeCodeInstallError.ioFailed(
                path: candidate.path(percentEncoded: false),
                reason: error.localizedDescription
            )
        }
    }

    private static func writeJSONObject(
        _ object: [String: Any],
        to settingsURL: URL,
        fileManager: FileManager
    ) throws {
        let dir = settingsURL.deletingLastPathComponent()
        let path = settingsURL.path(percentEncoded: false)
        do {
            if !fileManager.fileExists(atPath: dir.path(percentEncoded: false)) {
                try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
            }
            var data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
            data.append(0x0A)
            try data.write(to: settingsURL, options: .atomic)
        } catch {
            throw ClaudeCodeInstallError.ioFailed(path: path, reason: error.localizedDescription)
        }
    }

    private static func backupTimestamp(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: date)
    }
}
