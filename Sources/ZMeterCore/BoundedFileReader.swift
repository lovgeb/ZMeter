#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif
import Foundation

/// Reads regular local files with an explicit upper byte cap using a single opened
/// POSIX file descriptor (`open` + `fstat` + bounded chunked `read`) to avoid
/// TOCTOU races, FIFO/device blocking, and unbounded memory allocation.
public enum BoundedFileReader {
    public static let defaultChunkSize = 64 * 1024
    public static let maxWidgetSnapshotBytes = 2 * 1024 * 1024
    public static let maxQuotaHistoryBytes = 4 * 1024 * 1024
    public static let maxSnapshotCacheBytes = 10 * 1024 * 1024
    public static let maxReaderDiskCacheBytes = 32 * 1024 * 1024
    public static let maxAntigravityManifestBytes = 16 * 1024 * 1024
    public static let maxInfoPlistBytes = 1 * 1024 * 1024
    public static let maxLocalConfigBytes = 1 * 1024 * 1024

    /// Reads the regular file at `url` if its size does not exceed `maxBytes`.
    ///
    /// - Parameters:
    ///   - url: Local file URL to read.
    ///   - maxBytes: Maximum permitted file size in bytes. Files larger than this limit are rejected.
    ///   - followSymlinks: When `false`, opens with `O_NOFOLLOW` so symlinks are rejected.
    ///     When `true` (default), symlinks are followed only if the opened target is a regular file.
    ///   - chunkSize: Maximum bytes requested per POSIX `read` call.
    /// - Returns: The file contents, or `nil` if the file does not exist, is not a regular file,
    ///   exceeds `maxBytes`, or cannot be read.
    public static func readData(
        at url: URL,
        maxBytes: Int,
        followSymlinks: Bool = true,
        chunkSize: Int = defaultChunkSize
    ) -> Data? {
        guard url.isFileURL, maxBytes >= 0 else { return nil }

        let path = trimmedTrailingSlash(url.path(percentEncoded: false))
        var flags = O_RDONLY | O_NONBLOCK | O_CLOEXEC
        if !followSymlinks {
            flags |= O_NOFOLLOW
        }

        let fileDescriptor = open(path, flags)
        guard fileDescriptor >= 0 else {
            if errno == ELOOP {
                logRejection(path: path, reason: "symlink_disallowed", maxBytes: maxBytes)
            }
            return nil
        }
        defer { close(fileDescriptor) }

        var fileStat = stat()
        guard fstat(fileDescriptor, &fileStat) == 0 else { return nil }

        guard (fileStat.st_mode & S_IFMT) == S_IFREG else {
            logRejection(path: path, reason: "non_regular_file", maxBytes: maxBytes)
            return nil
        }

        guard fileStat.st_size >= 0, UInt64(fileStat.st_size) <= UInt64(maxBytes) else {
            logRejection(path: path, reason: "exceeds_max_bytes", maxBytes: maxBytes)
            return nil
        }

        return readBoundedBytes(
            from: fileDescriptor,
            path: path,
            expectedSize: Int(fileStat.st_size),
            maxBytes: maxBytes,
            chunkSize: chunkSize
        )
    }

    private static func readBoundedBytes(
        from fileDescriptor: Int32,
        path: String,
        expectedSize: Int,
        maxBytes: Int,
        chunkSize: Int
    ) -> Data? {
        let step = max(1, chunkSize)
        let probeCap = maxBytes < Int.max ? maxBytes + 1 : Int.max
        let bufferSize = min(step, probeCap)
        var chunk = [UInt8](repeating: 0, count: bufferSize)
        var result = Data()
        if expectedSize > 0 {
            result.reserveCapacity(expectedSize)
        }

        while true {
            let remaining = maxBytes - result.count
            let toRead = remaining > 0 ? min(chunk.count, remaining) : 1
            let bytesRead = read(fileDescriptor, &chunk, toRead)
            if bytesRead > 0 {
                if remaining == 0 {
                    logRejection(path: path, reason: "grew_past_max_bytes", maxBytes: maxBytes)
                    return nil
                }
                result.append(chunk, count: bytesRead)
            } else if bytesRead == 0 {
                return result
            } else if errno == EINTR {
                continue
            } else {
                return nil
            }
        }
    }

    private static func trimmedTrailingSlash(_ path: String) -> String {
        var result = path
        while result.count > 1, result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }

    private static func logRejection(path: String, reason: String, maxBytes: Int) {
        ZMeterLogger.shared.warning(
            "Rejected file read (\(reason), maxBytes=\(maxBytes))",
            category: "file-reader",
            stage: "read",
            metadata: ["path": path, "reason": reason]
        )
    }
}
