#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif
import Foundation

/// POSIX file-security helpers for `ZMeterLogger` enforcing owner-only permissions
/// (`0o700` directories, `0o600` log files) and `O_NOFOLLOW` symlink rejection.
enum ZMeterLogFileSecurity {
    static let directoryMode: mode_t = POSIXFileSecurity.directoryMode
    static let fileMode: mode_t = POSIXFileSecurity.fileMode

    static func isRegularDirectory(atPath path: String) -> Bool {
        let cleanPath = POSIXFileSecurity.trimmedTrailingSlash(path)
        var dirStat = stat()
        guard lstat(cleanPath, &dirStat) == 0 else { return false }
        return (dirStat.st_mode & S_IFMT) == S_IFDIR
    }

    static func isRegularFile(atPath path: String) -> Bool {
        let cleanPath = POSIXFileSecurity.trimmedTrailingSlash(path)
        var fileStat = stat()
        guard lstat(cleanPath, &fileStat) == 0 else { return false }
        return (fileStat.st_mode & S_IFMT) == S_IFREG
    }

    /// Returns `true` if `path` does not exist (`ENOENT`) or is a regular file (not a symlink or directory).
    static func isAbsentOrRegularFile(atPath path: String) -> Bool {
        let cleanPath = POSIXFileSecurity.trimmedTrailingSlash(path)
        var fileStat = stat()
        if lstat(cleanPath, &fileStat) != 0 {
            return errno == ENOENT
        }
        return (fileStat.st_mode & S_IFMT) == S_IFREG
    }

    /// Ensures `dirURL` exists as a regular directory (never a symlink) and tightens its mode
    /// to `0o700` when owned by the current effective user.
    static func prepareSecureDirectory(at dirURL: URL, fileManager: FileManager) -> Bool {
        let dirPath = POSIXFileSecurity.trimmedTrailingSlash(dirURL.path(percentEncoded: false))
        var dirStat = stat()
        if lstat(dirPath, &dirStat) != 0 {
            guard errno == ENOENT else { return false }
            let attributes: [FileAttributeKey: Any] = [.posixPermissions: NSNumber(value: Int(directoryMode))]
            do {
                try fileManager.createDirectory(
                    at: dirURL,
                    withIntermediateDirectories: true,
                    attributes: attributes
                )
            } catch {
                return false
            }
            guard lstat(dirPath, &dirStat) == 0 else { return false }
        }

        guard (dirStat.st_mode & S_IFMT) == S_IFDIR, case let .opened(opened) = POSIXFileSecurity.openVerified(
            path: dirPath,
            flags: O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC,
            expectedType: .directory
        ) else {
            return false
        }
        defer { close(opened.fileDescriptor) }

        POSIXFileSecurity.tightenPermissions(
            fileDescriptor: opened.fileDescriptor,
            fileStat: opened.fileStat,
            mode: directoryMode,
            requireEffectiveUserOwnership: true
        )
        return true
    }

    /// Opens `logURL` with `O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC` and mode `0o600`,
    /// verifies `S_ISREG`, tightens permissions with `fchmod(fd, 0o600)`, and writes all bytes.
    @discardableResult
    static func appendSecurely(_ data: Data, to logURL: URL) -> Bool {
        let flags = O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC
        guard case let .opened(opened) = POSIXFileSecurity.openVerified(
            path: logURL.path(percentEncoded: false),
            flags: flags,
            mode: fileMode,
            expectedType: .regularFile
        ) else {
            return false
        }
        defer { close(opened.fileDescriptor) }

        POSIXFileSecurity.tightenPermissions(
            fileDescriptor: opened.fileDescriptor,
            fileStat: opened.fileStat,
            mode: fileMode,
            requireEffectiveUserOwnership: false
        )

        return POSIXFileSecurity.writeAll(data, to: opened.fileDescriptor) == nil
    }

    /// Tightens an existing regular file to `0o600` without following symbolic links.
    @discardableResult
    static func tightenRegularFilePermissions(atPath path: String) -> Bool {
        guard case let .opened(opened) = POSIXFileSecurity.openVerified(
            path: path,
            flags: O_RDONLY | O_NOFOLLOW | O_CLOEXEC,
            expectedType: .regularFile
        ) else {
            return false
        }
        defer { close(opened.fileDescriptor) }

        POSIXFileSecurity.tightenPermissions(
            fileDescriptor: opened.fileDescriptor,
            fileStat: opened.fileStat,
            mode: fileMode,
            requireEffectiveUserOwnership: true
        )
        return true
    }

    /// Reads `logURL` using `O_RDONLY | O_NOFOLLOW | O_CLOEXEC` after verifying both
    /// the parent directory (`lstat` `S_IFDIR`) and the opened descriptor (`fstat` `S_IFREG`).
    static func readSecureRegularFile(at logURL: URL) -> Data? {
        let parentPath = POSIXFileSecurity.trimmedTrailingSlash(
            logURL.deletingLastPathComponent().path(percentEncoded: false)
        )
        guard isRegularDirectory(atPath: parentPath), case let .opened(opened) = POSIXFileSecurity.openVerified(
            path: logURL.path(percentEncoded: false),
            flags: O_RDONLY | O_NOFOLLOW | O_CLOEXEC,
            expectedType: .regularFile
        ) else {
            return nil
        }
        defer { close(opened.fileDescriptor) }

        return POSIXFileSecurity.readAll(from: opened.fileDescriptor)
    }
}
