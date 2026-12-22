import Foundation

public enum CLIInstallError: Error, LocalizedError, Equatable, Sendable {
    case bundledBinaryNotFound(expectedPath: String)
    case conflictWithNonSymlink(path: String)
    case installFailed(path: String, reason: String)

    public var errorDescription: String? {
        localizedDescription(chinese: prefersChinese)
    }

    public func localizedDescription(chinese: Bool) -> String {
        switch self {
        case .bundledBinaryNotFound:
            L("Bundled zmeter binary not found inside ZMeter.app.", chinese: chinese)
        case let .conflictWithNonSymlink(path):
            String(format: L("Cannot replace non-symlink file at %@.", chinese: chinese), path)
        case let .installFailed(path, reason):
            String(
                format: L("Failed to install CLI symlink at %@: %@", chinese: chinese),
                path,
                reason
            )
        }
    }
}

public struct CLIInstallResult: Equatable, Sendable {
    public let sourcePath: String
    public let destinationPath: String
    public let usedFallbackDirectory: Bool

    public init(sourcePath: String, destinationPath: String, usedFallbackDirectory: Bool) {
        self.sourcePath = sourcePath
        self.destinationPath = destinationPath
        self.usedFallbackDirectory = usedFallbackDirectory
    }
}

/// Symlinks the bundled `zmeter` CLI binary from `ZMeter.app/Contents/Helpers/zmeter`
/// into `/opt/homebrew/bin/zmeter` (when writable on Apple Silicon), then `/usr/local/bin/zmeter`,
/// falling back to `~/.local/bin/zmeter`.
public enum CLIInstaller {
    public static let binaryName = "zmeter"
    public static let homebrewInstallDirectory = URL(filePath: "/opt/homebrew/bin", directoryHint: .isDirectory)
    public static let primaryInstallDirectory = URL(filePath: "/usr/local/bin", directoryHint: .isDirectory)

    public static var fallbackInstallDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".local/bin", directoryHint: .isDirectory)
    }

    public static var defaultInstallDirectories: [URL] {
        [homebrewInstallDirectory, primaryInstallDirectory, fallbackInstallDirectory]
    }

    public static func bundledBinaryURL(
        bundle: Bundle = .main,
        fileManager: FileManager = .default
    ) -> URL? {
        let helpersCLI = bundle.bundleURL
            .appending(path: "Contents/Helpers", directoryHint: .isDirectory)
            .appending(component: binaryName, directoryHint: .notDirectory)
        if fileManager.isExecutableFile(atPath: helpersCLI.path(percentEncoded: false)) {
            return helpersCLI
        }
        return nil
    }

    public static func existingInstallPath(
        candidateDirs: [URL] = defaultInstallDirectories,
        fileManager: FileManager = .default
    ) -> String? {
        for dir in candidateDirs {
            let candidate = dir.appending(component: binaryName, directoryHint: .notDirectory)
            let candidatePath = candidate.path(percentEncoded: false)
            if fileManager.fileExists(atPath: candidatePath)
                || (try? fileManager.destinationOfSymbolicLink(atPath: candidatePath)) != nil
            {
                return candidatePath
            }
        }
        return nil
    }

    public static func existingInstallPath(
        primaryDir: URL,
        fallbackDir: URL = fallbackInstallDirectory,
        fileManager: FileManager = .default
    ) -> String? {
        existingInstallPath(candidateDirs: [primaryDir, fallbackDir], fileManager: fileManager)
    }

    public static func installBundledCLI(
        bundle: Bundle = .main,
        candidateDirs: [URL] = defaultInstallDirectories,
        fileManager: FileManager = .default
    ) throws -> CLIInstallResult {
        guard let sourceURL = bundledBinaryURL(bundle: bundle, fileManager: fileManager) else {
            let expected = bundle.bundleURL
                .appending(path: "Contents/Helpers", directoryHint: .isDirectory)
                .appending(component: binaryName, directoryHint: .notDirectory)
                .path(percentEncoded: false)
            throw CLIInstallError.bundledBinaryNotFound(expectedPath: expected)
        }
        return try install(
            sourceURL: sourceURL,
            candidateDirs: candidateDirs,
            fileManager: fileManager
        )
    }

    public static func install(
        sourceURL: URL,
        primaryDir: URL,
        fallbackDir: URL = fallbackInstallDirectory,
        fileManager: FileManager = .default
    ) throws -> CLIInstallResult {
        try install(
            sourceURL: sourceURL,
            candidateDirs: [primaryDir, fallbackDir],
            fileManager: fileManager
        )
    }

    public static func install(
        sourceURL: URL,
        candidateDirs: [URL] = defaultInstallDirectories,
        fileManager: FileManager = .default
    ) throws -> CLIInstallResult {
        let resolvedSource = sourceURL.standardizedFileURL
        let resolvedSourcePath = resolvedSource.path(percentEncoded: false)
        guard fileManager.isExecutableFile(atPath: resolvedSourcePath) else {
            throw CLIInstallError.bundledBinaryNotFound(expectedPath: resolvedSourcePath)
        }

        let dirs = candidateDirs.isEmpty ? defaultInstallDirectories : candidateDirs
        let fallbackDir = dirs.last ?? fallbackInstallDirectory
        let preferredDirs = dirs.dropLast()
        let selectedPreferred = preferredDirs.first { canUseDirectory($0, fileManager: fileManager) }
        let targetDir = selectedPreferred ?? fallbackDir
        let usedFallback = selectedPreferred == nil && dirs.count > 1

        let destination = targetDir.appending(component: binaryName, directoryHint: .notDirectory)
        let destinationPath = destination.path(percentEncoded: false)
        do {
            if !fileManager.fileExists(atPath: targetDir.path(percentEncoded: false)) {
                try fileManager.createDirectory(at: targetDir, withIntermediateDirectories: true)
            }
            if isSymlink(atPath: destinationPath, fileManager: fileManager) {
                try fileManager.removeItem(at: destination)
            } else if fileManager.fileExists(atPath: destinationPath) {
                throw CLIInstallError.conflictWithNonSymlink(path: destinationPath)
            }
            try fileManager.createSymbolicLink(at: destination, withDestinationURL: resolvedSource)
        } catch let error as CLIInstallError {
            throw error
        } catch {
            throw CLIInstallError.installFailed(
                path: destinationPath,
                reason: error.localizedDescription
            )
        }

        return CLIInstallResult(
            sourcePath: resolvedSourcePath,
            destinationPath: destinationPath,
            usedFallbackDirectory: usedFallback
        )
    }

    private static func canUseDirectory(_ dir: URL, fileManager: FileManager) -> Bool {
        var isDirectory: ObjCBool = false
        let dirPath = dir.path(percentEncoded: false)
        if fileManager.fileExists(atPath: dirPath, isDirectory: &isDirectory) {
            return isDirectory.boolValue && fileManager.isWritableFile(atPath: dirPath)
        }
        let parent = dir.deletingLastPathComponent()
        return fileManager.isWritableFile(atPath: parent.path(percentEncoded: false))
    }

    private static func isSymlink(atPath path: String, fileManager: FileManager) -> Bool {
        guard let attrs = try? fileManager.attributesOfItem(atPath: path) else { return false }
        guard let fileType = attrs[.type] as? FileAttributeType else { return false }
        return fileType == .typeSymbolicLink
    }
}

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
        guard fileManager.fileExists(atPath: path) else { return unconfigured }
        guard let data = try? Data(contentsOf: settingsURL) else { return unconfigured }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return unconfigured }
        guard let statusLine = root["statusLine"] as? [String: Any] else { return unconfigured }
        guard let command = statusLine["command"] as? String else { return unconfigured }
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
