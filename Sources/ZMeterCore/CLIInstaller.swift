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
            return L("Bundled zmeter binary not found inside ZMeter.app.", chinese: chinese)
        case .conflictWithNonSymlink(let path):
            return String(format: L("Cannot replace non-symlink file at %@.", chinese: chinese), path)
        case .installFailed(let path, let reason):
            return String(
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

/// Symlinks the bundled `zmeter` CLI binary from `ZMeter.app/Contents/MacOS/zmeter`
/// into `/usr/local/bin/zmeter`, falling back to `~/.local/bin/zmeter` when
/// `/usr/local/bin` is not writable.
public enum CLIInstaller {
    public static let binaryName = "zmeter"
    public static let primaryInstallDirectory = URL(fileURLWithPath: "/usr/local/bin", isDirectory: true)

    public static var fallbackInstallDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/bin", isDirectory: true)
    }

    public static func bundledBinaryURL(
        bundle: Bundle = .main,
        fileManager: FileManager = .default
    ) -> URL? {
        if let executableDir = bundle.executableURL?.deletingLastPathComponent() {
            let sibling = executableDir.appendingPathComponent(binaryName, isDirectory: false)
            if fileManager.isExecutableFile(atPath: sibling.path) {
                return sibling
            }
        }
        let appMacOS = bundle.bundleURL
            .appendingPathComponent("Contents/MacOS", isDirectory: true)
            .appendingPathComponent(binaryName, isDirectory: false)
        if fileManager.isExecutableFile(atPath: appMacOS.path) {
            return appMacOS
        }
        return nil
    }

    public static func existingInstallPath(
        primaryDir: URL = primaryInstallDirectory,
        fallbackDir: URL = fallbackInstallDirectory,
        fileManager: FileManager = .default
    ) -> String? {
        for dir in [primaryDir, fallbackDir] {
            let candidate = dir.appendingPathComponent(binaryName, isDirectory: false)
            if fileManager.fileExists(atPath: candidate.path)
                || (try? fileManager.destinationOfSymbolicLink(atPath: candidate.path)) != nil {
                return candidate.path
            }
        }
        return nil
    }

    public static func installBundledCLI(
        bundle: Bundle = .main,
        primaryDir: URL = primaryInstallDirectory,
        fallbackDir: URL = fallbackInstallDirectory,
        fileManager: FileManager = .default
    ) throws -> CLIInstallResult {
        guard let sourceURL = bundledBinaryURL(bundle: bundle, fileManager: fileManager) else {
            let expected = bundle.bundleURL
                .appendingPathComponent("Contents/MacOS", isDirectory: true)
                .appendingPathComponent(binaryName, isDirectory: false)
                .path
            throw CLIInstallError.bundledBinaryNotFound(expectedPath: expected)
        }
        return try install(
            sourceURL: sourceURL,
            primaryDir: primaryDir,
            fallbackDir: fallbackDir,
            fileManager: fileManager
        )
    }

    public static func install(
        sourceURL: URL,
        primaryDir: URL = primaryInstallDirectory,
        fallbackDir: URL = fallbackInstallDirectory,
        fileManager: FileManager = .default
    ) throws -> CLIInstallResult {
        let resolvedSource = sourceURL.standardizedFileURL
        guard fileManager.isExecutableFile(atPath: resolvedSource.path) else {
            throw CLIInstallError.bundledBinaryNotFound(expectedPath: resolvedSource.path)
        }

        let targetDir: URL
        let usedFallback: Bool
        if canUseDirectory(primaryDir, fileManager: fileManager) {
            targetDir = primaryDir
            usedFallback = false
        } else {
            targetDir = fallbackDir
            usedFallback = true
        }

        let destination = targetDir.appendingPathComponent(binaryName, isDirectory: false)
        do {
            if !fileManager.fileExists(atPath: targetDir.path) {
                try fileManager.createDirectory(at: targetDir, withIntermediateDirectories: true)
            }
            if isSymlink(atPath: destination.path, fileManager: fileManager) {
                try fileManager.removeItem(at: destination)
            } else if fileManager.fileExists(atPath: destination.path) {
                throw CLIInstallError.conflictWithNonSymlink(path: destination.path)
            }
            try fileManager.createSymbolicLink(at: destination, withDestinationURL: resolvedSource)
        } catch let error as CLIInstallError {
            throw error
        } catch {
            throw CLIInstallError.installFailed(
                path: destination.path,
                reason: error.localizedDescription
            )
        }

        return CLIInstallResult(
            sourcePath: resolvedSource.path,
            destinationPath: destination.path,
            usedFallbackDirectory: usedFallback
        )
    }

    private static func canUseDirectory(_ dir: URL, fileManager: FileManager) -> Bool {
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: dir.path, isDirectory: &isDirectory) {
            return isDirectory.boolValue && fileManager.isWritableFile(atPath: dir.path)
        }
        let parent = dir.deletingLastPathComponent()
        return fileManager.isWritableFile(atPath: parent.path)
    }

    private static func isSymlink(atPath path: String, fileManager: FileManager) -> Bool {
        guard let attrs = try? fileManager.attributesOfItem(atPath: path),
              let fileType = attrs[.type] as? FileAttributeType else {
            return false
        }
        return fileType == .typeSymbolicLink
    }
}
