#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif
import Foundation

/// POSIX file-security helpers for `ZMeterLogger` enforcing owner-only permissions
/// (`0o700` directories, `0o600` log files) and `O_NOFOLLOW` symlink rejection.
enum ZMeterLogFileSecurity {
    static let directoryMode: mode_t = 0o700
    static let fileMode: mode_t = 0o600

    static func isRegularDirectory(atPath path: String) -> Bool {
        let cleanPath = trimmedTrailingSlash(path)
        var dirStat = stat()
        guard lstat(cleanPath, &dirStat) == 0 else { return false }
        return (dirStat.st_mode & S_IFMT) == S_IFDIR
    }

    static func isRegularFile(atPath path: String) -> Bool {
        let cleanPath = trimmedTrailingSlash(path)
        var fileStat = stat()
        guard lstat(cleanPath, &fileStat) == 0 else { return false }
        return (fileStat.st_mode & S_IFMT) == S_IFREG
    }

    /// Returns `true` if `path` does not exist (`ENOENT`) or is a regular file (not a symlink or directory).
    static func isAbsentOrRegularFile(atPath path: String) -> Bool {
        let cleanPath = trimmedTrailingSlash(path)
        var fileStat = stat()
        if lstat(cleanPath, &fileStat) != 0 {
            return errno == ENOENT
        }
        return (fileStat.st_mode & S_IFMT) == S_IFREG
    }

    /// Ensures `dirURL` exists as a regular directory (never a symlink) and tightens its mode
    /// to `0o700` when owned by the current effective user.
    static func prepareSecureDirectory(at dirURL: URL, fileManager: FileManager) -> Bool {
        let dirPath = trimmedTrailingSlash(dirURL.path(percentEncoded: false))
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

        guard (dirStat.st_mode & S_IFMT) == S_IFDIR else { return false }

        let dirDescriptor = open(dirPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dirDescriptor >= 0 else { return false }
        defer { close(dirDescriptor) }

        var openedStat = stat()
        let isValidDir = fstat(dirDescriptor, &openedStat) == 0 && (openedStat.st_mode & S_IFMT) == S_IFDIR
        guard isValidDir else { return false }

        if openedStat.st_uid == geteuid() {
            _ = fchmod(dirDescriptor, directoryMode)
        }
        return true
    }

    /// Opens `logURL` with `O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC` and mode `0o600`,
    /// verifies `S_ISREG`, tightens permissions with `fchmod(fd, 0o600)`, and writes all bytes.
    @discardableResult
    static func appendSecurely(_ data: Data, to logURL: URL) -> Bool {
        let flags = O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC
        let fileDescriptor = open(trimmedTrailingSlash(logURL.path(percentEncoded: false)), flags, fileMode)
        guard fileDescriptor >= 0 else { return false }
        defer { close(fileDescriptor) }

        var fileStat = stat()
        let isRegular = fstat(fileDescriptor, &fileStat) == 0 && (fileStat.st_mode & S_IFMT) == S_IFREG
        guard isRegular else { return false }

        _ = fchmod(fileDescriptor, fileMode)

        return writeAll(data, to: fileDescriptor)
    }

    /// Tightens an existing regular file to `0o600` without following symbolic links.
    @discardableResult
    static func tightenRegularFilePermissions(atPath path: String) -> Bool {
        let fileDescriptor = open(trimmedTrailingSlash(path), O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fileDescriptor >= 0 else { return false }
        defer { close(fileDescriptor) }

        var fileStat = stat()
        let isRegular = fstat(fileDescriptor, &fileStat) == 0 && (fileStat.st_mode & S_IFMT) == S_IFREG
        guard isRegular else { return false }

        if fileStat.st_uid == geteuid() {
            _ = fchmod(fileDescriptor, fileMode)
        }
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
        return readAll(from: opened.descriptor)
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
        let parentPath = trimmedTrailingSlash(logURL.deletingLastPathComponent().path(percentEncoded: false))
        guard isRegularDirectory(atPath: parentPath) else { return nil }

        let fileDescriptor = open(
            trimmedTrailingSlash(logURL.path(percentEncoded: false)),
            O_RDONLY | O_NOFOLLOW | O_CLOEXEC
        )
        guard fileDescriptor >= 0 else { return nil }

        var fileStat = stat()
        let isRegular = fstat(fileDescriptor, &fileStat) == 0 && (fileStat.st_mode & S_IFMT) == S_IFREG
        guard isRegular else {
            close(fileDescriptor)
            return nil
        }

        return OpenedRegularFile(descriptor: fileDescriptor, size: Int64(fileStat.st_size))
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

    private static func trimmedTrailingSlash(_ path: String) -> String {
        var result = path
        while result.count > 1, result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }

    private static func writeAll(_ data: Data, to fileDescriptor: Int32) -> Bool {
        var success = true
        data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            var offset = 0
            while offset < rawBuffer.count {
                let written = write(fileDescriptor, baseAddress.advanced(by: offset), rawBuffer.count - offset)
                if written > 0 {
                    offset += written
                } else if written < 0, errno == EINTR {
                    continue
                } else {
                    success = false
                    break
                }
            }
        }
        return success
    }

    private static func readAll(from fileDescriptor: Int32) -> Data? {
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 16384)
        while true {
            let bytesRead = read(fileDescriptor, &buffer, buffer.count)
            if bytesRead > 0 {
                result.append(buffer, count: bytesRead)
            } else if bytesRead == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                return nil
            }
        }
        return result
    }
}
