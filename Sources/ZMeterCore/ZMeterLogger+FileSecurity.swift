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

    struct OpenedAppendFile {
        let fileDescriptor: Int32
        let size: UInt64
        let device: dev_t
        let inode: ino_t
    }

    /// Prepares the parent directory (`0o700`, non-symlink), opens `logURL` with
    /// `O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC` and mode `0o600`,
    /// verifies `S_ISREG`, and tightens permissions with `fchmod(fd, 0o600)`.
    static func openSecureAppendDescriptor(at logURL: URL, fileManager: FileManager) -> OpenedAppendFile? {
        let dir = logURL.deletingLastPathComponent()
        guard prepareSecureDirectory(at: dir, fileManager: fileManager) else { return nil }

        let flags = O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC
        guard case let .opened(opened) = POSIXFileSecurity.openVerified(
            path: logURL.path(percentEncoded: false),
            flags: flags,
            mode: fileMode,
            expectedType: .regularFile
        ) else {
            return nil
        }

        POSIXFileSecurity.tightenPermissions(
            fileDescriptor: opened.fileDescriptor,
            fileStat: opened.fileStat,
            mode: fileMode,
            requireEffectiveUserOwnership: false
        )

        return OpenedAppendFile(
            fileDescriptor: opened.fileDescriptor,
            size: UInt64(max(0, opened.fileStat.st_size)),
            device: opened.fileStat.st_dev,
            inode: opened.fileStat.st_ino
        )
    }

    /// Verifies via `lstat` that `logURL` still exists as a regular file matching `(expectedDevice, expectedInode)`.
    /// Returns its current byte size if valid, or `nil` if deleted, replaced, or turned into a symlink.
    static func validateOpenAppendDescriptor(
        at logURL: URL,
        expectedDevice: dev_t,
        expectedInode: ino_t
    ) -> UInt64? {
        let cleanPath = POSIXFileSecurity.trimmedTrailingSlash(logURL.path(percentEncoded: false))
        var pathStat = stat()
        if lstat(cleanPath, &pathStat) != 0 { return nil }
        if (pathStat.st_mode & S_IFMT) != S_IFREG { return nil }
        if pathStat.st_dev != expectedDevice || pathStat.st_ino != expectedInode { return nil }
        return UInt64(max(0, pathStat.st_size))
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

    static let defaultTailChunkSize = 16384

    private struct OpenedRegularFile {
        let descriptor: Int32
        let size: Int64
    }

    /// Reads `logURL` using `O_RDONLY | O_NOFOLLOW | O_CLOEXEC` after verifying both
    /// the parent directory (`lstat` `S_IFDIR`) and the opened descriptor (`fstat` `S_IFREG`).
    static func readSecureRegularFile(at logURL: URL) -> Data? {
        guard let opened = openSecureRegularFile(at: logURL) else { return nil }
        defer { close(opened.descriptor) }
        return POSIXFileSecurity.readAll(from: opened.descriptor)
    }

    /// Reads trailing chunks of `logURL` backwards from EOF until at least `maxLines` complete
    /// non-empty lines are captured or byte offset 0 is reached. Enforces the same `lstat`
    /// directory check, `O_RDONLY | O_NOFOLLOW | O_CLOEXEC`, and `fstat` `S_IFREG` checks.
    static func readSecureTailOfRegularFile(
        at logURL: URL,
        maxLines: Int,
        chunkSize: Int = defaultTailChunkSize
    ) -> Data? {
        guard maxLines > 0 else { return Data() }
        guard let opened = openSecureRegularFile(at: logURL) else { return nil }
        defer { close(opened.descriptor) }
        guard opened.size > 0 else { return Data() }

        let step = Int64(max(1, chunkSize))
        var offset = opened.size
        var reversedChunks: [Data] = []
        var nonEmptyLines = 0
        var currentLineHasContent = false

        while offset > 0, nonEmptyLines < maxLines {
            let nextOffset = max(0, offset - step)
            let bytesToRead = Int(offset - nextOffset)
            guard let chunk = readRange(from: opened.descriptor, offset: nextOffset, count: bytesToRead) else {
                return nil
            }
            reversedChunks.append(chunk)
            countCompletedLinesBackwards(
                in: chunk,
                nonEmptyLines: &nonEmptyLines,
                currentLineHasContent: &currentLineHasContent
            )
            offset = nextOffset
        }

        return assembleTailChunks(reversedChunks, reachedStartOfFile: offset == 0)
    }

    private static func openSecureRegularFile(at logURL: URL) -> OpenedRegularFile? {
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

        return OpenedRegularFile(descriptor: opened.fileDescriptor, size: Int64(opened.fileStat.st_size))
    }

    private static func readRange(from fileDescriptor: Int32, offset: Int64, count: Int) -> Data? {
        guard count > 0 else { return Data() }
        var data = Data(count: count)
        var totalRead = 0
        let succeeded = data.withUnsafeMutableBytes { rawBuffer -> Bool in
            guard let baseAddress = rawBuffer.baseAddress else { return false }
            while totalRead < count {
                let bytesRead = pread(
                    fileDescriptor,
                    baseAddress.advanced(by: totalRead),
                    count - totalRead,
                    off_t(offset + Int64(totalRead))
                )
                if bytesRead > 0 {
                    totalRead += bytesRead
                } else if bytesRead == 0 {
                    break
                } else if errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
        guard succeeded else { return nil }
        if totalRead < count {
            data.removeSubrange(totalRead ..< count)
        }
        return data
    }

    private static func countCompletedLinesBackwards(
        in chunk: Data,
        nonEmptyLines: inout Int,
        currentLineHasContent: inout Bool
    ) {
        for byte in chunk.reversed() {
            if byte == 0x0A {
                if currentLineHasContent {
                    nonEmptyLines += 1
                    currentLineHasContent = false
                }
            } else if byte != 0x0D {
                currentLineHasContent = true
            }
        }
    }

    private static func assembleTailChunks(_ reversedChunks: [Data], reachedStartOfFile: Bool) -> Data {
        let totalBytes = reversedChunks.reduce(0) { $0 + $1.count }
        var combined = Data()
        combined.reserveCapacity(totalBytes)
        for chunk in reversedChunks.reversed() {
            combined.append(chunk)
        }
        guard !reachedStartOfFile else { return combined }
        guard let firstNewlineIndex = combined.firstIndex(of: 0x0A) else { return Data() }
        let startAfterNewline = combined.index(after: firstNewlineIndex)
        guard startAfterNewline < combined.endIndex else { return Data() }
        return Data(combined[startAfterNewline...])
    }
}
