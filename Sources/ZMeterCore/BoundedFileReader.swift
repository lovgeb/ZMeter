#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif
import Foundation

/// Reads regular local files with an explicit upper byte cap using a single opened
/// POSIX file descriptor (`open` + `fstat` + bounded chunked `read`/`pread`) to avoid
/// TOCTOU races, FIFO/device blocking, and unbounded memory allocation.
public enum BoundedFileReader {
    /// Snapshot of POSIX file identity and modification metadata for a verified regular file.
    public struct FileMetadata: Equatable, Sendable {
        public let deviceID: Int64
        public let inode: UInt64
        public let size: Int64
        public let mtimeSeconds: Int64
        public let mtimeNanoseconds: Int64

        init(fileStat: stat) {
            let timestamp = POSIXFileSecurity.fileModificationTimestamp(from: fileStat)
            deviceID = Int64(fileStat.st_dev)
            inode = UInt64(fileStat.st_ino)
            size = Int64(fileStat.st_size)
            mtimeSeconds = timestamp.seconds
            mtimeNanoseconds = timestamp.nanoseconds
        }
    }

    /// Result of a bounded offset read containing the read bytes, verified file metadata,
    /// and the byte offset where reading started.
    public struct OffsetReadResult: Equatable, Sendable {
        public let data: Data
        public let metadata: FileMetadata
        public let offset: Int64
    }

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

        let path = POSIXFileSecurity.trimmedTrailingSlash(url.path(percentEncoded: false))
        var flags = O_RDONLY | O_NONBLOCK | O_CLOEXEC
        if !followSymlinks {
            flags |= O_NOFOLLOW
        }

        switch POSIXFileSecurity.openVerified(
            path: path,
            flags: flags,
            expectedType: .regularFile
        ) {
        case let .opened(opened):
            defer { close(opened.fileDescriptor) }
            return readOpenedRegularFile(
                opened,
                path: path,
                maxBytes: maxBytes,
                chunkSize: chunkSize
            )
        case let .openFailed(errorCode):
            if errorCode == ELOOP {
                logRejection(path: path, reason: "symlink_disallowed", maxBytes: maxBytes)
            }
            return nil
        case .statFailed:
            return nil
        case .unexpectedFileType:
            logRejection(path: path, reason: "non_regular_file", maxBytes: maxBytes)
            return nil
        }
    }

    /// Reads verified regular-file POSIX metadata without opening or reading file contents.
    public static func readMetadata(
        at url: URL,
        followSymlinks: Bool = false
    ) -> FileMetadata? {
        guard url.isFileURL else { return nil }
        let path = POSIXFileSecurity.trimmedTrailingSlash(url.path(percentEncoded: false))
        guard let fileStat = POSIXFileSecurity.statVerifiedRegularFile(
            path: path,
            followSymlinks: followSymlinks
        ) else {
            return nil
        }
        return FileMetadata(fileStat: fileStat)
    }

    /// Reads regular-file bytes starting at `offset` via `POSIXFileSecurity.openVerified` and `pread`,
    /// enforcing symlink policy, regular-file checks, and a total file size cap of `maxBytes`.
    public static func readData(
        at url: URL,
        fromOffset offset: Int64,
        maxBytes: Int,
        followSymlinks: Bool = false,
        chunkSize: Int = defaultChunkSize
    ) -> OffsetReadResult? {
        guard url.isFileURL, maxBytes >= 0, offset >= 0, UInt64(offset) <= UInt64(maxBytes) else {
            return nil
        }

        let path = POSIXFileSecurity.trimmedTrailingSlash(url.path(percentEncoded: false))
        var flags = O_RDONLY | O_NONBLOCK | O_CLOEXEC
        if !followSymlinks {
            flags |= O_NOFOLLOW
        }

        switch POSIXFileSecurity.openVerified(
            path: path,
            flags: flags,
            expectedType: .regularFile
        ) {
        case let .opened(opened):
            defer { close(opened.fileDescriptor) }
            return readOpenedRegularFile(
                opened,
                path: path,
                fromOffset: offset,
                maxBytes: maxBytes,
                chunkSize: chunkSize
            )
        case let .openFailed(errorCode):
            if errorCode == ELOOP {
                logRejection(path: path, reason: "symlink_disallowed", maxBytes: maxBytes)
            }
            return nil
        case .statFailed:
            return nil
        case .unexpectedFileType:
            logRejection(path: path, reason: "non_regular_file", maxBytes: maxBytes)
            return nil
        }
    }

    private static func readOpenedRegularFile(
        _ opened: POSIXFileSecurity.OpenedDescriptor,
        path: String,
        fromOffset offset: Int64,
        maxBytes: Int,
        chunkSize: Int
    ) -> OffsetReadResult? {
        guard opened.fileStat.st_size >= 0, UInt64(opened.fileStat.st_size) <= UInt64(maxBytes) else {
            logRejection(path: path, reason: "exceeds_max_bytes", maxBytes: maxBytes)
            return nil
        }
        let fileSize = Int64(opened.fileStat.st_size)
        guard offset <= fileSize else {
            return nil
        }
        let expectedRemaining = Int(fileSize - offset)
        switch POSIXFileSecurity.readBoundedBytes(
            from: opened.fileDescriptor,
            fromOffset: offset,
            expectedSize: expectedRemaining,
            maxBytes: maxBytes,
            chunkSize: chunkSize
        ) {
        case let .data(data):
            return OffsetReadResult(
                data: data,
                metadata: FileMetadata(fileStat: opened.fileStat),
                offset: offset
            )
        case .exceededMaxBytes:
            logRejection(path: path, reason: "grew_past_max_bytes", maxBytes: maxBytes)
            return nil
        case .readFailed:
            return nil
        }
    }

    private static func readOpenedRegularFile(
        _ opened: POSIXFileSecurity.OpenedDescriptor,
        path: String,
        maxBytes: Int,
        chunkSize: Int
    ) -> Data? {
        guard opened.fileStat.st_size >= 0, UInt64(opened.fileStat.st_size) <= UInt64(maxBytes) else {
            logRejection(path: path, reason: "exceeds_max_bytes", maxBytes: maxBytes)
            return nil
        }
        switch POSIXFileSecurity.readBoundedBytes(
            from: opened.fileDescriptor,
            expectedSize: Int(opened.fileStat.st_size),
            maxBytes: maxBytes,
            chunkSize: chunkSize
        ) {
        case let .data(data):
            return data
        case .exceededMaxBytes:
            logRejection(path: path, reason: "grew_past_max_bytes", maxBytes: maxBytes)
            return nil
        case .readFailed:
            return nil
        }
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
