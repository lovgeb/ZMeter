#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif
import Foundation

extension JSONLStream {
    /// Opens `file` via POSIX `open(O_RDONLY | O_NONBLOCK | O_CLOEXEC)` (plus
    /// `O_NOFOLLOW` when `followSymlinks` is `false`), verifies `S_IFREG` via
    /// `fstat` on the opened descriptor to avoid TOCTOU races and FIFO/device
    /// hangs, and wraps the verified descriptor in a `FileHandle`.
    static func openRegularFileHandle(
        at file: URL,
        followSymlinks: Bool
    ) throws -> FileHandle {
        guard file.isFileURL else {
            throw StreamError.invalidFileURL
        }

        let path = trimmedTrailingSlash(file.path(percentEncoded: false))
        var flags = O_RDONLY | O_NONBLOCK | O_CLOEXEC
        if !followSymlinks {
            flags |= O_NOFOLLOW
        }

        var fileDescriptor: Int32
        repeat {
            fileDescriptor = open(path, flags)
        } while fileDescriptor < 0 && errno == EINTR

        guard fileDescriptor >= 0 else {
            let errorCode = errno
            if !followSymlinks, errorCode == ELOOP {
                throw StreamError.symlinkDisallowed
            }
            throw StreamError.openFailed(errno: errorCode)
        }

        var fileStat = stat()
        guard fstat(fileDescriptor, &fileStat) == 0 else {
            let errorCode = errno
            close(fileDescriptor)
            throw StreamError.statFailed(errno: errorCode)
        }

        guard (fileStat.st_mode & S_IFMT) == S_IFREG else {
            close(fileDescriptor)
            throw StreamError.nonRegularFile
        }

        return FileHandle(fileDescriptor: fileDescriptor, closeOnDealloc: true)
    }

    private static func trimmedTrailingSlash(_ path: String) -> String {
        var result = path
        while result.count > 1, result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }
}
