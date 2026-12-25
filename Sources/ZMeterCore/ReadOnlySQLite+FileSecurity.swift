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
    static let directoryMode: mode_t = POSIXFileSecurity.directoryMode
    static let fileMode: mode_t = POSIXFileSecurity.fileMode

    /// Opens `dirURL` with `O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC`, verifies
    /// `S_IFDIR` via `fstat`, and tightens permissions to `0o700` with `fchmod`.
    static func verifyAndTightenDirectory(at dirURL: URL) throws {
        switch POSIXFileSecurity.openVerified(
            path: dirURL.path(percentEncoded: false),
            flags: O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC,
            expectedType: .directory
        ) {
        case let .opened(opened):
            defer { close(opened.fileDescriptor) }
            if let chmodError = POSIXFileSecurity.tightenPermissions(
                fileDescriptor: opened.fileDescriptor,
                fileStat: opened.fileStat,
                mode: directoryMode,
                requireEffectiveUserOwnership: false
            ) {
                throw POSIXFileSecurity.posixError(chmodError)
            }
        case let .openFailed(errorCode), let .statFailed(errorCode):
            throw POSIXFileSecurity.posixError(errorCode)
        case .unexpectedFileType:
            throw POSIXFileSecurity.posixError(ENOTDIR)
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

        try POSIXFileSecurity.streamContents(
            from: sourceDescriptor,
            to: destinationDescriptor
        )
    }

    private static func openSourceRegularFile(
        at sourceURL: URL,
        ignoreMissingSource: Bool
    ) throws -> Int32? {
        switch POSIXFileSecurity.openVerified(
            path: sourceURL.path(percentEncoded: false),
            flags: O_RDONLY | O_NOFOLLOW | O_CLOEXEC,
            expectedType: .regularFile
        ) {
        case let .opened(opened):
            return opened.fileDescriptor
        case let .openFailed(errorCode):
            if ignoreMissingSource, errorCode == ENOENT {
                return nil
            }
            throw POSIXFileSecurity.posixError(errorCode)
        case let .statFailed(errorCode):
            throw POSIXFileSecurity.posixError(errorCode)
        case .unexpectedFileType:
            throw POSIXFileSecurity.posixError(EINVAL)
        }
    }

    private static func createDestinationRegularFile(at destinationURL: URL) throws -> Int32 {
        let destinationFlags = O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC
        switch POSIXFileSecurity.openVerified(
            path: destinationURL.path(percentEncoded: false),
            flags: destinationFlags,
            mode: fileMode,
            expectedType: .regularFile
        ) {
        case let .opened(opened):
            if let chmodError = POSIXFileSecurity.tightenPermissions(
                fileDescriptor: opened.fileDescriptor,
                fileStat: opened.fileStat,
                mode: fileMode,
                requireEffectiveUserOwnership: false
            ) {
                close(opened.fileDescriptor)
                throw POSIXFileSecurity.posixError(chmodError)
            }
            return opened.fileDescriptor
        case let .openFailed(errorCode), let .statFailed(errorCode):
            throw POSIXFileSecurity.posixError(errorCode)
        case .unexpectedFileType:
            throw POSIXFileSecurity.posixError(EINVAL)
        }
    }
}
