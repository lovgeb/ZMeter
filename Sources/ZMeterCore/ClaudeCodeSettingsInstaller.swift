import Foundation

public enum ClaudeCodeInstallError: Error, LocalizedError, Equatable, Sendable {
    case invalidJSON(path: String)
    case ioFailed(path: String, reason: String)

    public var errorDescription: String? {
        localizedDescription(chinese: prefersChinese)
    }

    public func localizedDescription(chinese: Bool) -> String {
        switch self {
        case let .invalidJSON(path):
            String(
                format: L("Cannot update %@ because it does not contain a valid JSON object.", chinese: chinese),
                path
            )
        case let .ioFailed(path, reason):
            String(
                format: L("Failed to update %@: %@", chinese: chinese),
                path,
                reason
            )
        }
    }
}

public struct ClaudeCodeStatus: Equatable, Sendable {
    public let isConfigured: Bool
    public let settingsPath: String
    public let currentCommand: String?

    public init(isConfigured: Bool, settingsPath: String, currentCommand: String?) {
        self.isConfigured = isConfigured
        self.settingsPath = settingsPath
        self.currentCommand = currentCommand
    }
}

public struct ClaudeCodeInstallResult: Equatable, Sendable {
    public let settingsPath: String
    public let backupPath: String?
    public let command: String

    public init(settingsPath: String, backupPath: String?, command: String) {
        self.settingsPath = settingsPath
        self.backupPath = backupPath
        self.command = command
    }
}

public struct ClaudeCodeResetResult: Equatable, Sendable {
    public let settingsPath: String
    public let backupPath: String?
    public let removedEntry: Bool

    public init(settingsPath: String, backupPath: String?, removedEntry: Bool) {
        self.settingsPath = settingsPath
        self.backupPath = backupPath
        self.removedEntry = removedEntry
    }
}

/// Non-destructively installs or resets the ZMeter `statusLine` entry in `~/.claude/settings.json`
/// while preserving all unrelated keys and writing a timestamped backup before every change.
public enum ClaudeCodeSettingsInstaller {
    public static let defaultStatuslineCommand = "zmeter statusline"

    public static var defaultSettingsURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".claude", directoryHint: .isDirectory)
            .appending(component: "settings.json", directoryHint: .notDirectory)
    }

    public static func shellSnippet(command: String = defaultStatuslineCommand) -> String {
        "# zsh prompt\nRPROMPT='$(\(command))'\n# tmux status-right\nset -g status-right '#(\(command))'"
    }

    public static func status(
        settingsURL: URL = defaultSettingsURL,
        fileManager: FileManager = .default
    ) -> ClaudeCodeStatus {
        let path = settingsURL.path(percentEncoded: false)
        let unconfigured = ClaudeCodeStatus(isConfigured: false, settingsPath: path, currentCommand: nil)
        guard fileManager.fileExists(atPath: path), let data = try? Data(contentsOf: settingsURL),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let statusLine = root["statusLine"] as? [String: Any],
              let command = statusLine["command"] as? String else { return unconfigured }
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        return ClaudeCodeStatus(
            isConfigured: trimmed.contains(CLIInstaller.binaryName),
            settingsPath: path,
            currentCommand: trimmed.isEmpty ? nil : trimmed
        )
    }

    public static func install(
        command: String = defaultStatuslineCommand,
        settingsURL: URL = defaultSettingsURL,
        now: Date = Date(),
        fileManager: FileManager = .default
    ) throws -> ClaudeCodeInstallResult {
        let path = settingsURL.path(percentEncoded: false)
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveCommand = trimmed.isEmpty ? defaultStatuslineCommand : trimmed

        var root: [String: Any] = [:]
        var backupPath: String?
        if fileManager.fileExists(atPath: path) {
            let existingData = try readData(at: settingsURL, path: path)
            root = try parseJSONObject(from: existingData, path: path)
            backupPath = try writeBackup(existingData, beside: settingsURL, now: now, fileManager: fileManager)
        }

        root["statusLine"] = ["type": "command", "command": effectiveCommand]
        try writeJSONObject(root, to: settingsURL, fileManager: fileManager)
        return ClaudeCodeInstallResult(settingsPath: path, backupPath: backupPath, command: effectiveCommand)
    }

    public static func reset(
        settingsURL: URL = defaultSettingsURL,
        now: Date = Date(),
        fileManager: FileManager = .default
    ) throws -> ClaudeCodeResetResult {
        let path = settingsURL.path(percentEncoded: false)
        guard fileManager.fileExists(atPath: path) else {
            return ClaudeCodeResetResult(settingsPath: path, backupPath: nil, removedEntry: false)
        }

        let existingData = try readData(at: settingsURL, path: path)
        var root = try parseJSONObject(from: existingData, path: path)
        guard root["statusLine"] != nil else {
            return ClaudeCodeResetResult(settingsPath: path, backupPath: nil, removedEntry: false)
        }

        let backupPath = try writeBackup(existingData, beside: settingsURL, now: now, fileManager: fileManager)
        root.removeValue(forKey: "statusLine")
        try writeJSONObject(root, to: settingsURL, fileManager: fileManager)
        return ClaudeCodeResetResult(settingsPath: path, backupPath: backupPath, removedEntry: true)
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
