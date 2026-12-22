#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif
import Foundation

/// POSIX file-security helpers for `ReadOnlySQLite.makeCopy` enforcing owner-only
/// permissions (`0o700` scratch directories, `0o600` copied files) and `O_NOFOLLOW`
/// symlink rejection on both sources and destinations.
enum ReadOnlySQLiteFileSecurity {
    static let directoryMode: mode_t = 0o700
    static let fileMode: mode_t = 0o600
    private static let copyBufferSize = 65536

    /// Opens `dirURL` with `O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC`, verifies
    /// `S_IFDIR` via `fstat`, and tightens permissions to `0o700` with `fchmod`.
    static func verifyAndTightenDirectory(at dirURL: URL) throws {
        let dirPath = trimmedTrailingSlash(dirURL.path(percentEncoded: false))
        let dirDescriptor = open(dirPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dirDescriptor >= 0 else {
            throw posixError(errno)
        }
        defer { close(dirDescriptor) }

        var dirStat = stat()
        guard fstat(dirDescriptor, &dirStat) == 0 else {
            throw posixError(errno)
        }
        guard (dirStat.st_mode & S_IFMT) == S_IFDIR else {
            throw posixError(ENOTDIR)
        }
        guard fchmod(dirDescriptor, directoryMode) == 0 else {
            throw posixError(errno)
        }
    }

    /// Copies a regular file from `sourceURL` to `destinationURL` without following
    /// symbolic links, creating the destination with `O_CREAT | O_EXCL | O_NOFOLLOW`
    /// and enforcing `0o600` permissions via `fchmod`.
    ///
    /// When `ignoreMissingSource` is `true`, an `ENOENT` error while opening `sourceURL`
    /// is treated as an absent optional sidecar and returns cleanly; symlinks (`ELOOP`)
    /// and non-regular files always throw.
    static func copyRegularFile(
        from sourceURL: URL,
        to destinationURL: URL,
        ignoreMissingSource: Bool
    ) throws {
        guard let sourceDescriptor = try openSourceRegularFile(
            at: sourceURL,
            ignoreMissingSource: ignoreMissingSource
        ) else {
            return
        }
        defer { close(sourceDescriptor) }

        let destinationDescriptor = try createDestinationRegularFile(at: destinationURL)
        defer { close(destinationDescriptor) }

        try streamContents(from: sourceDescriptor, to: destinationDescriptor)
    }

    private static func openSourceRegularFile(
        at sourceURL: URL,
        ignoreMissingSource: Bool
    ) throws -> Int32? {
        let sourcePath = trimmedTrailingSlash(sourceURL.path(percentEncoded: false))
        let sourceDescriptor = open(sourcePath, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        if sourceDescriptor < 0 {
            let openError = errno
            if ignoreMissingSource, openError == ENOENT {
                return nil
            }
            throw posixError(openError)
        }

        var sourceStat = stat()
        guard fstat(sourceDescriptor, &sourceStat) == 0 else {
            let statError = errno
            close(sourceDescriptor)
            throw posixError(statError)
        }
        guard (sourceStat.st_mode & S_IFMT) == S_IFREG else {
            close(sourceDescriptor)
            throw posixError(EINVAL)
        }
        return sourceDescriptor
    }

    private static func createDestinationRegularFile(at destinationURL: URL) throws -> Int32 {
        let destinationPath = trimmedTrailingSlash(destinationURL.path(percentEncoded: false))
        let destinationFlags = O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC
        let destinationDescriptor = open(destinationPath, destinationFlags, fileMode)
        guard destinationDescriptor >= 0 else {
            throw posixError(errno)
        }

        var destinationStat = stat()
        guard fstat(destinationDescriptor, &destinationStat) == 0 else {
            let statError = errno
            close(destinationDescriptor)
            throw posixError(statError)
        }
        guard (destinationStat.st_mode & S_IFMT) == S_IFREG else {
            close(destinationDescriptor)
            throw posixError(EINVAL)
        }
        guard fchmod(destinationDescriptor, fileMode) == 0 else {
            let chmodError = errno
            close(destinationDescriptor)
            throw posixError(chmodError)
        }
        return destinationDescriptor
    }

    private static func streamContents(
        from sourceDescriptor: Int32,
        to destinationDescriptor: Int32
    ) throws {
        var buffer = [UInt8](repeating: 0, count: copyBufferSize)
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
                try writeAll(
                    baseAddress: baseAddress,
                    count: bytesRead,
                    to: destinationDescriptor
                )
            }
        }
    }

    private static func writeAll(
        baseAddress: UnsafeMutableRawPointer,
        count: Int,
        to destinationDescriptor: Int32
    ) throws {
        var offset = 0
        while offset < count {
            let bytesWritten = write(
                destinationDescriptor,
                baseAddress.advanced(by: offset),
                count - offset
            )
            if bytesWritten > 0 {
                offset += bytesWritten
            } else if bytesWritten < 0, errno == EINTR {
                continue
            } else {
                let errorCode = bytesWritten < 0 ? errno : EIO
                throw posixError(errorCode)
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

    private static func posixError(_ code: Int32) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(code))
    }
}
