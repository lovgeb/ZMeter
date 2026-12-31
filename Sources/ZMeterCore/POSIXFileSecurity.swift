#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif
import Foundation

/// Shared POSIX file-security primitives for `BoundedFileReader`,
/// `ReadOnlySQLiteFileSecurity`, and `ZMeterLogFileSecurity`.
enum POSIXFileSecurity {
    static let directoryMode: mode_t = 0o700
    static let fileMode: mode_t = 0o600
    static let defaultReadBufferSize = 16384
    static let defaultCopyBufferSize = 65536

    enum ExpectedFileType {
        case regularFile
        case directory

        var modeMask: mode_t {
            switch self {
            case .regularFile:
                S_IFREG
            case .directory:
                S_IFDIR
            }
        }
    }

    struct OpenedDescriptor {
        let fileDescriptor: Int32
        let fileStat: stat
    }

    enum OpenResult {
        case opened(OpenedDescriptor)
        case openFailed(Int32)
        case statFailed(Int32)
        case unexpectedFileType(stat)
    }

    enum BoundedReadResult {
        case data(Data)
        case exceededMaxBytes
        case readFailed(Int32)
    }

    static func trimmedTrailingSlash(_ path: String) -> String {
        var result = path
        while result.count > 1, result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }

    static func posixError(_ code: Int32) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(code))
    }

    static func openVerified(
        path: String,
        flags: Int32,
        mode: mode_t? = nil,
        expectedType: ExpectedFileType
    ) -> OpenResult {
        let cleanPath = trimmedTrailingSlash(path)
        let fileDescriptor: Int32 = if let mode {
            open(cleanPath, flags, mode)
        } else {
            open(cleanPath, flags)
        }
        guard fileDescriptor >= 0 else {
            return .openFailed(errno)
        }

        var fileStat = stat()
        guard fstat(fileDescriptor, &fileStat) == 0 else {
            let statError = errno
            close(fileDescriptor)
            return .statFailed(statError)
        }
        guard (fileStat.st_mode & S_IFMT) == expectedType.modeMask else {
            close(fileDescriptor)
            return .unexpectedFileType(fileStat)
        }
        return .opened(OpenedDescriptor(fileDescriptor: fileDescriptor, fileStat: fileStat))
    }

    /// Tightens permissions on an opened descriptor with `fchmod`.
    /// Returns `nil` on success (or when skipped due to ownership mismatch),
    /// or the POSIX `errno` if `fchmod` fails.
    @discardableResult
    static func tightenPermissions(
        fileDescriptor: Int32,
        fileStat: stat,
        mode: mode_t,
        requireEffectiveUserOwnership: Bool
    ) -> Int32? {
        if requireEffectiveUserOwnership, fileStat.st_uid != geteuid() {
            return nil
        }
        return fchmod(fileDescriptor, mode) == 0 ? nil : errno
    }

    /// Writes `count` bytes from `baseAddress` to `fileDescriptor`, retrying on `EINTR`.
    /// Returns `nil` on success, or the POSIX error code on failure.
    static func writeAll(
        baseAddress: UnsafeRawPointer,
        count: Int,
        to fileDescriptor: Int32
    ) -> Int32? {
        var offset = 0
        while offset < count {
            let bytesWritten = write(
                fileDescriptor,
                baseAddress.advanced(by: offset),
                count - offset
            )
            if bytesWritten > 0 {
                offset += bytesWritten
            } else if bytesWritten < 0, errno == EINTR {
                continue
            } else {
                return bytesWritten < 0 ? errno : EIO
            }
        }
        return nil
    }

    /// Writes all bytes in `data` to `fileDescriptor`, retrying on `EINTR`.
    /// Returns `nil` on success, or the POSIX error code on failure.
    static func writeAll(_ data: Data, to fileDescriptor: Int32) -> Int32? {
        data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return nil }
            return writeAll(
                baseAddress: baseAddress,
                count: rawBuffer.count,
                to: fileDescriptor
            )
        }
    }

    /// Reads all remaining bytes from `fileDescriptor`, retrying on `EINTR`.
    static func readAll(
        from fileDescriptor: Int32,
        bufferSize: Int = defaultReadBufferSize
    ) -> Data? {
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: max(1, bufferSize))
        while true {
            let bytesRead = read(fileDescriptor, &buffer, buffer.count)
            if bytesRead > 0 {
                result.append(buffer, count: bytesRead)
            } else if bytesRead == 0 {
                return result
            } else if errno == EINTR {
                continue
            } else {
                return nil
            }
        }
    }

    /// Streams all bytes from `sourceDescriptor` to `destinationDescriptor`, retrying on `EINTR`.
    static func streamContents(
        from sourceDescriptor: Int32,
        to destinationDescriptor: Int32,
        bufferSize: Int = defaultCopyBufferSize
    ) throws {
        var buffer = [UInt8](repeating: 0, count: max(1, bufferSize))
        try buffer.withUnsafeMutableBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            while true {
                let bytesRead = read(sourceDescriptor, baseAddress, rawBuffer.count)
                if bytesRead == 0 {
                    break
                }
                if bytesRead < 0 {
                    if errno == EINTR {
                        continue
                    }
                    throw posixError(errno)
                }
                if let writeError = writeAll(
                    baseAddress: baseAddress,
                    count: bytesRead,
                    to: destinationDescriptor
                ) {
                    throw posixError(writeError)
                }
            }
        }
    }

    /// Reads up to `maxBytes` from `fileDescriptor` in chunks, retrying on `EINTR`,
    /// and probes one extra byte past `maxBytes` to detect concurrent file growth.
    static func readBoundedBytes(
        from fileDescriptor: Int32,
        expectedSize: Int,
        maxBytes: Int,
        chunkSize: Int
    ) -> BoundedReadResult {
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
                    return .exceededMaxBytes
                }
                result.append(chunk, count: bytesRead)
            } else if bytesRead == 0 {
                return .data(result)
            } else if errno == EINTR {
                continue
            } else {
                return .readFailed(errno)
            }
        }
    }
}

extension POSIXFileSecurity {
    /// Extracts `(seconds, nanoseconds)` modification time from a POSIX `stat` struct.
    static func fileModificationTimestamp(from fileStat: stat) -> (seconds: Int64, nanoseconds: Int64) {
        #if canImport(Darwin)
            return (Int64(fileStat.st_mtimespec.tv_sec), Int64(fileStat.st_mtimespec.tv_nsec))
        #elseif canImport(Glibc)
            return (Int64(fileStat.st_mtim.tv_sec), Int64(fileStat.st_mtim.tv_nsec))
        #else
            return (0, 0)
        #endif
    }

    /// Stats `path` (using `lstat` when `followSymlinks` is `false`) and returns the `stat`
    /// struct only if the target is a regular file.
    static func statVerifiedRegularFile(path: String, followSymlinks: Bool) -> stat? {
        let cleanPath = trimmedTrailingSlash(path)
        var fileStat = stat()
        let status: Int32 = followSymlinks
            ? stat(cleanPath, &fileStat)
            : lstat(cleanPath, &fileStat)
        guard status == 0, (fileStat.st_mode & S_IFMT) == S_IFREG else {
            return nil
        }
        return fileStat
    }

    /// Reads bytes starting at `fromOffset` up to a total file size of `maxBytes` using `pread`,
    /// retrying on `EINTR` and probing one extra byte past `maxBytes` to detect concurrent growth.
    static func readBoundedBytes(
        from fileDescriptor: Int32,
        fromOffset: Int64,
        expectedSize: Int,
        maxBytes: Int,
        chunkSize: Int
    ) -> BoundedReadResult {
        guard fromOffset >= 0, maxBytes >= 0, UInt64(fromOffset) <= UInt64(maxBytes) else {
            return .exceededMaxBytes
        }
        let maxRemainingBytes = maxBytes - Int(fromOffset)
        let step = max(1, chunkSize)
        let probeCap = maxRemainingBytes < Int.max ? maxRemainingBytes + 1 : Int.max
        let bufferSize = min(step, probeCap)
        var chunk = [UInt8](repeating: 0, count: bufferSize)
        var result = Data()
        if expectedSize > 0 {
            result.reserveCapacity(min(expectedSize, maxRemainingBytes))
        }

        while true {
            let remaining = maxRemainingBytes - result.count
            let toRead = remaining > 0 ? min(chunk.count, remaining) : 1
            let currentOffset = fromOffset + Int64(result.count)
            let bytesRead = pread(fileDescriptor, &chunk, toRead, off_t(currentOffset))
            if bytesRead > 0 {
                if remaining == 0 {
                    return .exceededMaxBytes
                }
                result.append(chunk, count: bytesRead)
            } else if bytesRead == 0 {
                return .data(result)
            } else if errno == EINTR {
                continue
            } else {
                return .readFailed(errno)
            }
        }
    }
}
