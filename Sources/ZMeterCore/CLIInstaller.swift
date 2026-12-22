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
    public static let quickStartCommand = "zmeter statusline"
    public static let primaryInstallDirectory = URL(filePath: "/usr/local/bin", directoryHint: .isDirectory)

    public static var fallbackInstallDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".local/bin", directoryHint: .isDirectory)
    }

    public static var defaultInstallDirectories: [URL] {
        [homebrewInstallDirectory, primaryInstallDirectory, fallbackInstallDirectory]
    }

    public static func isDirectoryOnPATH(
        _ directory: URL,
        pathEnvironment: String? = ProcessInfo.processInfo.environment["PATH"],
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> Bool {
        guard let pathEnvironment, !pathEnvironment.isEmpty else {
            return false
        }
        let targetPath = normalizeDirectoryPath(directory.standardizedFileURL.path(percentEncoded: false))
        let homePath = normalizeDirectoryPath(homeDirectory.standardizedFileURL.path(percentEncoded: false))

        for rawEntry in pathEnvironment.split(separator: ":", omittingEmptySubsequences: true) {
            let expanded = expandHomePrefix(String(rawEntry), homePath: homePath)
            guard expanded.hasPrefix("/") else { continue }
            let normalized = normalizeDirectoryPath(
                URL(filePath: expanded, directoryHint: .isDirectory)
                    .standardizedFileURL
                    .path(percentEncoded: false)
            )
            if normalized == targetPath {
                return true
            }
        }
        return false
    }

    public static func pathExportSnippet(
        for directory: URL = fallbackInstallDirectory,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String {
        let dirPath = normalizeDirectoryPath(directory.standardizedFileURL.path(percentEncoded: false))
        let homePath = normalizeDirectoryPath(homeDirectory.standardizedFileURL.path(percentEncoded: false))
        if dirPath == homePath {
            return "export PATH=\"$HOME:$PATH\""
        }
        if homePath != "/", dirPath.hasPrefix(homePath + "/") {
            let suffix = String(dirPath.dropFirst(homePath.count))
            return "export PATH=\"$HOME\(suffix):$PATH\""
        }
        return "export PATH=\"\(dirPath):$PATH\""
    }

    public static func isFallbackInstallPath(
        _ installPath: String?,
        fallbackDir: URL = fallbackInstallDirectory
    ) -> Bool {
        guard let installPath, !installPath.isEmpty else {
            return false
        }
        let parentPath = normalizeDirectoryPath(
            URL(filePath: installPath, directoryHint: .notDirectory)
                .deletingLastPathComponent()
                .standardizedFileURL
                .path(percentEncoded: false)
        )
        let fallbackPath = normalizeDirectoryPath(fallbackDir.standardizedFileURL.path(percentEncoded: false))
        return parentPath == fallbackPath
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
        guard let attrs = try? fileManager.attributesOfItem(atPath: path),
              let fileType = attrs[.type] as? FileAttributeType else { return false }
        return fileType == .typeSymbolicLink
    }

    private static func normalizeDirectoryPath(_ path: String) -> String {
        var result = path
        while result.count > 1, result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }

    private static func expandHomePrefix(_ entry: String, homePath: String) -> String {
        if entry == "~" || entry == "$HOME" || entry == "${HOME}" {
            return homePath
        }
        let prefixes = ["~/", "$HOME/", "${HOME}/"]
        for prefix in prefixes where entry.hasPrefix(prefix) {
            let remainder = entry.dropFirst(prefix.count)
            return homePath == "/" ? "/\(remainder)" : "\(homePath)/\(remainder)"
        }
        return entry
    }
}
