#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif
import Foundation
import XCTest
@testable import ZMeterCore

final class JSONLStreamTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "JSONLStreamTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func createFIFO(at url: URL) {
        let path = url.path(percentEncoded: false)
        XCTAssertEqual(mkfifo(path, 0o600), 0)
    }

    private func collectForwardLines(
        in file: URL,
        fromOffset: UInt64 = 0,
        chunkSize: Int,
        maxLineBytes: Int
    ) throws -> (lines: [String], offset: UInt64) {
        var seen: [String] = []
        let offset = try JSONLStream.forEachLine(
            in: file,
            fromOffset: fromOffset,
            chunkSize: chunkSize,
            maxLineBytes: maxLineBytes
        ) { data in
            if let text = String(bytes: data, encoding: .utf8) {
                seen.append(text)
            }
            return true
        }
        return (seen, offset)
    }

    func testForEachLineSkipsOversizedLinesAcrossChunksAndInline() throws {
        let dir = try makeTempDir()
        let file = dir.appending(component: "oversized-forward.jsonl", directoryHint: .notDirectory)
        let exactLine = String(repeating: "a", count: 16)
        let oversizedLine = String(repeating: "x", count: 64)
        let content = "{\"id\":1}\n\(exactLine)\r\n\(oversizedLine)\n{\"id\":2}\r\n"
        try content.write(to: file, atomically: true, encoding: .utf8)

        for chunkSize in [1, 5, 16, 17, 256] {
            let result = try collectForwardLines(in: file, chunkSize: chunkSize, maxLineBytes: 16)
            XCTAssertEqual(result.lines, ["{\"id\":1}", exactLine, "{\"id\":2}"], "chunkSize=\(chunkSize)")
            XCTAssertEqual(result.offset, UInt64(content.utf8.count), "chunkSize=\(chunkSize)")
        }
    }

    func testForEachLineAdvancesPastOversizedUnterminatedEOFLine() throws {
        let dir = try makeTempDir()
        let file = dir.appending(component: "oversized-eof.jsonl", directoryHint: .notDirectory)
        let oversizedTail = String(repeating: "z", count: 80)
        let initial = "{\"id\":1}\n\(oversizedTail)"
        try initial.write(to: file, atomically: true, encoding: .utf8)

        let first = try collectForwardLines(in: file, chunkSize: 11, maxLineBytes: 24)
        XCTAssertEqual(first.lines, ["{\"id\":1}"])
        XCTAssertEqual(first.offset, UInt64(initial.utf8.count))

        // Re-reading from first.offset must not re-scan the oversized EOF line.
        let second = try collectForwardLines(in: file, fromOffset: first.offset, chunkSize: 11, maxLineBytes: 24)
        XCTAssertTrue(second.lines.isEmpty)
        XCTAssertEqual(second.offset, first.offset)

        // Appending the terminating newline and a valid line continues cleanly.
        let fileHandle = try FileHandle(forUpdating: file)
        try fileHandle.seekToEnd()
        try fileHandle.write(contentsOf: Data("\n{\"id\":2}\n".utf8))
        try fileHandle.close()

        let third = try collectForwardLines(in: file, fromOffset: second.offset, chunkSize: 11, maxLineBytes: 24)
        XCTAssertEqual(third.lines, ["{\"id\":2}"])
        XCTAssertGreaterThan(third.offset, second.offset)
    }

    func testForEachLinePreservesIncompleteTailRetryWithinCap() throws {
        let dir = try makeTempDir()
        let file = dir.appending(component: "retry-tail.jsonl", directoryHint: .notDirectory)
        let initial = "{\"id\":1}\n{\"id\":2"
        try initial.write(to: file, atomically: true, encoding: .utf8)

        var seen: [String] = []
        let offset1 = try JSONLStream.forEachLine(
            in: file,
            fromOffset: 0,
            chunkSize: 6,
            maxLineBytes: 32
        ) { data in
            guard let text = String(bytes: data, encoding: .utf8), text.hasSuffix("}") else {
                return false
            }
            seen.append(text)
            return true
        }

        XCTAssertEqual(seen, ["{\"id\":1}"])
        XCTAssertEqual(offset1, UInt64("{\"id\":1}\n".utf8.count))

        let fileHandle = try FileHandle(forUpdating: file)
        try fileHandle.seekToEnd()
        try fileHandle.write(contentsOf: Data("}\n".utf8))
        try fileHandle.close()

        var resumed: [String] = []
        let offset2 = try JSONLStream.forEachLine(
            in: file,
            fromOffset: offset1,
            chunkSize: 6,
            maxLineBytes: 32
        ) { data in
            if let text = String(bytes: data, encoding: .utf8) {
                resumed.append(text)
            }
            return true
        }
        XCTAssertEqual(resumed, ["{\"id\":2}"])
        XCTAssertEqual(offset2, UInt64("{\"id\":1}\n{\"id\":2}\n".utf8.count))
    }

    func testForEachLineReversedSkipsOversizedLinesAcrossChunksAndBoundaries() throws {
        let dir = try makeTempDir()
        let file = dir.appending(component: "oversized-reverse.jsonl", directoryHint: .notDirectory)
        let exactLine = String(repeating: "b", count: 16)
        let oversizedMiddle = String(repeating: "y", count: 72)
        let oversizedEOF = String(repeating: "w", count: 50)
        let content = "{\"id\":1}\n\(exactLine)\r\n\(oversizedMiddle)\n{\"id\":2}\n\(oversizedEOF)"
        try content.write(to: file, atomically: true, encoding: .utf8)

        for chunkSize in [5, 16, 17, 256] {
            var seen: [String] = []
            try JSONLStream.forEachLineReversed(
                in: file,
                chunkSize: chunkSize,
                maxLineBytes: 16
            ) { data in
                if let text = String(bytes: data, encoding: .utf8) {
                    seen.append(text)
                }
                return false
            }

            XCTAssertEqual(seen, ["{\"id\":2}", exactLine, "{\"id\":1}"], "chunkSize=\(chunkSize)")
        }
    }

    func testForEachLineReversedSkipsOversizedFirstLineAndSupportsEarlyStop() throws {
        let dir = try makeTempDir()
        let file = dir.appending(component: "oversized-first.jsonl", directoryHint: .notDirectory)
        let oversizedFirst = String(repeating: "p", count: 80)
        let content = "\(oversizedFirst)\n{\"id\":2}\r\n{\"id\":3}\n"
        try content.write(to: file, atomically: true, encoding: .utf8)

        var allLines: [String] = []
        try JSONLStream.forEachLineReversed(in: file, chunkSize: 9, maxLineBytes: 20) { data in
            if let text = String(bytes: data, encoding: .utf8) {
                allLines.append(text)
            }
            return false
        }
        XCTAssertEqual(allLines, ["{\"id\":3}", "{\"id\":2}"])

        var stoppedEarly: [String] = []
        try JSONLStream.forEachLineReversed(in: file, chunkSize: 9, maxLineBytes: 20) { data in
            if let text = String(bytes: data, encoding: .utf8) {
                stoppedEarly.append(text)
                return text == "{\"id\":3}"
            }
            return false
        }
        XCTAssertEqual(stoppedEarly, ["{\"id\":3}"])
    }

    func testLargeOversizedLineLinearScanForwardAndReversed() throws {
        let dir = try makeTempDir()
        let file = dir.appending(component: "large-oversized.jsonl", directoryHint: .notDirectory)
        let prefix = Data("{\"pos\":\"start\"}\n".utf8)
        let oversized = Data(repeating: UInt8(ascii: "m"), count: 4 * 1024 * 1024)
        let suffix = Data("\n{\"pos\":\"end\"}\n".utf8)

        var payload = Data(capacity: prefix.count + oversized.count + suffix.count)
        payload.append(prefix)
        payload.append(oversized)
        payload.append(suffix)
        try payload.write(to: file)

        var forwardSeen: [String] = []
        let consumed = try JSONLStream.forEachLine(
            in: file,
            fromOffset: 0,
            chunkSize: 4096,
            maxLineBytes: 1024
        ) { data in
            if let text = String(bytes: data, encoding: .utf8) {
                forwardSeen.append(text)
            }
            return true
        }
        XCTAssertEqual(forwardSeen, ["{\"pos\":\"start\"}", "{\"pos\":\"end\"}"])
        XCTAssertEqual(consumed, UInt64(payload.count))

        var reverseSeen: [String] = []
        try JSONLStream.forEachLineReversed(
            in: file,
            chunkSize: 4096,
            maxLineBytes: 1024
        ) { data in
            if let text = String(bytes: data, encoding: .utf8) {
                reverseSeen.append(text)
            }
            return false
        }
        XCTAssertEqual(reverseSeen, ["{\"pos\":\"end\"}", "{\"pos\":\"start\"}"])
    }

    func testRejectsFIFOWithoutBlocking() throws {
        let dir = try makeTempDir()
        let fifoURL = dir.appending(component: "transcript.fifo", directoryHint: .notDirectory)
        createFIFO(at: fifoURL)

        let forwardStart = Date()
        XCTAssertThrowsError(try JSONLStream.forEachLine(in: fifoURL) { _ in true }) { error in
            XCTAssertEqual(error as? JSONLStream.StreamError, .nonRegularFile)
        }
        XCTAssertLessThan(Date().timeIntervalSince(forwardStart), 1.0)

        let reverseStart = Date()
        XCTAssertThrowsError(try JSONLStream.forEachLineReversed(in: fifoURL) { _ in false }) { error in
            XCTAssertEqual(error as? JSONLStream.StreamError, .nonRegularFile)
        }
        XCTAssertLessThan(Date().timeIntervalSince(reverseStart), 1.0)
    }

    func testRejectsSymlinkToDevZeroAndNonRegularFilesImmediately() throws {
        let dir = try makeTempDir()
        let devZeroLink = dir.appending(component: "zero-link.jsonl", directoryHint: .notDirectory)
        try FileManager.default.createSymbolicLink(
            at: devZeroLink,
            withDestinationURL: URL(filePath: "/dev/zero")
        )

        let start = Date()
        XCTAssertThrowsError(try JSONLStream.forEachLine(in: devZeroLink) { _ in true }) { error in
            XCTAssertEqual(error as? JSONLStream.StreamError, .nonRegularFile)
        }
        XCTAssertThrowsError(try JSONLStream.forEachLineReversed(in: devZeroLink) { _ in false }) { error in
            XCTAssertEqual(error as? JSONLStream.StreamError, .nonRegularFile)
        }
        XCTAssertThrowsError(
            try JSONLStream.forEachLine(in: devZeroLink, followSymlinks: false) { _ in true }
        ) { error in
            XCTAssertEqual(error as? JSONLStream.StreamError, .symlinkDisallowed)
        }
        XCTAssertThrowsError(
            try JSONLStream.forEachLineReversed(in: devZeroLink, followSymlinks: false) { _ in false }
        ) { error in
            XCTAssertEqual(error as? JSONLStream.StreamError, .symlinkDisallowed)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.0)

        XCTAssertThrowsError(try JSONLStream.forEachLine(in: dir) { _ in true }) { error in
            XCTAssertEqual(error as? JSONLStream.StreamError, .nonRegularFile)
        }
        XCTAssertThrowsError(try JSONLStream.forEachLineReversed(in: dir) { _ in false }) { error in
            XCTAssertEqual(error as? JSONLStream.StreamError, .nonRegularFile)
        }
        XCTAssertThrowsError(try JSONLStream.forEachLine(in: URL(filePath: "/dev/null")) { _ in true }) { error in
            XCTAssertEqual(error as? JSONLStream.StreamError, .nonRegularFile)
        }
    }
}
