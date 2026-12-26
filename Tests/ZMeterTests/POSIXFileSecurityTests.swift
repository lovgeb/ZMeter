#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif
import Foundation
import XCTest
@testable import ZMeterCore

final class POSIXFileSecurityTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "POSIXFileSecurityTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func posixMode(atPath path: String) throws -> mode_t {
        var fileStat = stat()
        XCTAssertEqual(lstat(path, &fileStat), 0)
        return fileStat.st_mode & 0o777
    }

    func testModeConstantsAndTrimmedTrailingSlash() {
        XCTAssertEqual(POSIXFileSecurity.directoryMode, 0o700)
        XCTAssertEqual(POSIXFileSecurity.fileMode, 0o600)
        XCTAssertEqual(POSIXFileSecurity.trimmedTrailingSlash("/"), "/")
        XCTAssertEqual(POSIXFileSecurity.trimmedTrailingSlash("///"), "/")
        XCTAssertEqual(POSIXFileSecurity.trimmedTrailingSlash("/tmp/dir/"), "/tmp/dir")
        XCTAssertEqual(POSIXFileSecurity.trimmedTrailingSlash("/tmp/dir///"), "/tmp/dir")
        XCTAssertEqual(POSIXFileSecurity.trimmedTrailingSlash("relative/path/"), "relative/path")
        XCTAssertEqual(POSIXFileSecurity.trimmedTrailingSlash(""), "")
    }

    func testOpenVerifiedHandlesRegularFilesAndDirectories() throws {
        let dir = try makeTempDir()
        let fileURL = dir.appending(component: "sample.txt", directoryHint: .notDirectory)
        try Data("hello".utf8).write(to: fileURL)

        if case let .opened(opened) = POSIXFileSecurity.openVerified(
            path: fileURL.path(percentEncoded: false),
            flags: O_RDONLY | O_NOFOLLOW | O_CLOEXEC,
            expectedType: .regularFile
        ) {
            close(opened.fileDescriptor)
            XCTAssertEqual(opened.fileStat.st_size, 5)
        } else {
            XCTFail("Expected regular file openVerified to succeed")
        }

        if case let .opened(openedDir) = POSIXFileSecurity.openVerified(
            path: dir.path(percentEncoded: false) + "///",
            flags: O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC,
            expectedType: .directory
        ) {
            close(openedDir.fileDescriptor)
        } else {
            XCTFail("Expected directory openVerified to succeed")
        }
    }

    func testOpenVerifiedRejectsSymlinksTypeMismatchAndMissingFiles() throws {
        let dir = try makeTempDir()
        let fileURL = dir.appending(component: "sample.txt", directoryHint: .notDirectory)
        try Data("hello".utf8).write(to: fileURL)

        let linkURL = dir.appending(component: "link.txt", directoryHint: .notDirectory)
        try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: fileURL)

        if case let .openFailed(errorCode) = POSIXFileSecurity.openVerified(
            path: linkURL.path(percentEncoded: false),
            flags: O_RDONLY | O_NOFOLLOW | O_CLOEXEC,
            expectedType: .regularFile
        ) {
            XCTAssertEqual(errorCode, ELOOP)
        } else {
            XCTFail("Expected symlink openVerified with O_NOFOLLOW to fail with ELOOP")
        }

        if case .unexpectedFileType = POSIXFileSecurity.openVerified(
            path: dir.path(percentEncoded: false),
            flags: O_RDONLY | O_NOFOLLOW | O_CLOEXEC,
            expectedType: .regularFile
        ) {
            // Expected directory to fail .regularFile check.
        } else {
            XCTFail("Expected directory opened as .regularFile to return .unexpectedFileType")
        }

        let missingURL = dir.appending(component: "missing.txt", directoryHint: .notDirectory)
        if case let .openFailed(errorCode) = POSIXFileSecurity.openVerified(
            path: missingURL.path(percentEncoded: false),
            flags: O_RDONLY | O_NOFOLLOW | O_CLOEXEC,
            expectedType: .regularFile
        ) {
            XCTAssertEqual(errorCode, ENOENT)
        } else {
            XCTFail("Expected missing file to fail with ENOENT")
        }
    }

    func testTightenPermissionsSupportsOwnershipGuardAndUnconditionalMode() throws {
        let dir = try makeTempDir()
        let fileURL = dir.appending(component: "perms.txt", directoryHint: .notDirectory)
        try Data("secret".utf8).write(to: fileURL)
        let path = fileURL.path(percentEncoded: false)
        XCTAssertEqual(chmod(path, 0o644), 0)

        guard case let .opened(opened) = POSIXFileSecurity.openVerified(
            path: path,
            flags: O_RDONLY | O_NOFOLLOW | O_CLOEXEC,
            expectedType: .regularFile
        ) else {
            XCTFail("Expected openVerified to succeed")
            return
        }
        defer { close(opened.fileDescriptor) }

        var foreignStat = opened.fileStat
        foreignStat.st_uid = geteuid() &+ 1
        let skipped = POSIXFileSecurity.tightenPermissions(
            fileDescriptor: opened.fileDescriptor,
            fileStat: foreignStat,
            mode: POSIXFileSecurity.fileMode,
            requireEffectiveUserOwnership: true
        )
        XCTAssertNil(skipped)
        XCTAssertEqual(try posixMode(atPath: path), 0o644)

        let tightened = POSIXFileSecurity.tightenPermissions(
            fileDescriptor: opened.fileDescriptor,
            fileStat: opened.fileStat,
            mode: POSIXFileSecurity.fileMode,
            requireEffectiveUserOwnership: true
        )
        XCTAssertNil(tightened)
        XCTAssertEqual(try posixMode(atPath: path), 0o600)

        XCTAssertEqual(chmod(path, 0o644), 0)
        let unconditional = POSIXFileSecurity.tightenPermissions(
            fileDescriptor: opened.fileDescriptor,
            fileStat: foreignStat,
            mode: POSIXFileSecurity.fileMode,
            requireEffectiveUserOwnership: false
        )
        XCTAssertNil(unconditional)
        XCTAssertEqual(try posixMode(atPath: path), 0o600)
    }

    func testWriteAllReadAllAndStreamContents() throws {
        let dir = try makeTempDir()
        let srcURL = dir.appending(component: "source.bin", directoryHint: .notDirectory)
        let dstURL = dir.appending(component: "dest.bin", directoryHint: .notDirectory)
        let payload = Data(repeating: 0x5A, count: 25000)

        guard case let .opened(writer) = POSIXFileSecurity.openVerified(
            path: srcURL.path(percentEncoded: false),
            flags: O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
            mode: POSIXFileSecurity.fileMode,
            expectedType: .regularFile
        ) else {
            XCTFail("Expected source file creation to succeed")
            return
        }
        XCTAssertNil(POSIXFileSecurity.writeAll(payload, to: writer.fileDescriptor))
        close(writer.fileDescriptor)

        guard case let .opened(reader) = POSIXFileSecurity.openVerified(
            path: srcURL.path(percentEncoded: false),
            flags: O_RDONLY | O_NOFOLLOW | O_CLOEXEC,
            expectedType: .regularFile
        ) else {
            XCTFail("Expected source open to succeed")
            return
        }
        XCTAssertEqual(POSIXFileSecurity.readAll(from: reader.fileDescriptor, bufferSize: 1024), payload)
        close(reader.fileDescriptor)

        guard case let .opened(streamSrc) = POSIXFileSecurity.openVerified(
            path: srcURL.path(percentEncoded: false),
            flags: O_RDONLY | O_NOFOLLOW | O_CLOEXEC,
            expectedType: .regularFile
        ), case let .opened(streamDst) = POSIXFileSecurity.openVerified(
            path: dstURL.path(percentEncoded: false),
            flags: O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
            mode: POSIXFileSecurity.fileMode,
            expectedType: .regularFile
        ) else {
            XCTFail("Expected stream descriptors to open")
            return
        }
        defer {
            close(streamSrc.fileDescriptor)
            close(streamDst.fileDescriptor)
        }
        try POSIXFileSecurity.streamContents(
            from: streamSrc.fileDescriptor,
            to: streamDst.fileDescriptor,
            bufferSize: 4096
        )
        XCTAssertEqual(try Data(contentsOf: dstURL), payload)
    }

    func testReadBoundedBytesReturnsDataAtCapAndDetectsOverflow() throws {
        let dir = try makeTempDir()
        let fileURL = dir.appending(component: "bounded.bin", directoryHint: .notDirectory)
        let payload = Data(repeating: 0x3C, count: 10000)
        try payload.write(to: fileURL)

        guard case let .opened(boundedReader) = POSIXFileSecurity.openVerified(
            path: fileURL.path(percentEncoded: false),
            flags: O_RDONLY | O_NOFOLLOW | O_CLOEXEC,
            expectedType: .regularFile
        ) else {
            XCTFail("Expected bounded reader open to succeed")
            return
        }
        defer { close(boundedReader.fileDescriptor) }

        if case let .data(readData) = POSIXFileSecurity.readBoundedBytes(
            from: boundedReader.fileDescriptor,
            expectedSize: payload.count,
            maxBytes: payload.count,
            chunkSize: 4096
        ) {
            XCTAssertEqual(readData, payload)
        } else {
            XCTFail("Expected bounded read at exact cap to succeed")
        }

        XCTAssertEqual(lseek(boundedReader.fileDescriptor, 0, SEEK_SET), 0)
        if case .exceededMaxBytes = POSIXFileSecurity.readBoundedBytes(
            from: boundedReader.fileDescriptor,
            expectedSize: payload.count,
            maxBytes: payload.count - 1,
            chunkSize: 4096
        ) {
            // Expected overflow detection.
        } else {
            XCTFail("Expected bounded read below payload size to return .exceededMaxBytes")
        }
    }
}
