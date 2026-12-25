#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif
import Foundation
import XCTest
@testable import ZMeterCore

final class JSONLStreamSecurityTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "JSONLStreamSecurityTests-\(UUID().uuidString)", directoryHint: .isDirectory)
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

    func testSymlinkToRegularFileRespectsFollowSymlinksFlag() throws {
        let dir = try makeTempDir()
        let target = dir.appending(component: "target.jsonl", directoryHint: .notDirectory)
        let content = "{\"id\":1}\n{\"id\":2}\n"
        try content.write(to: target, atomically: true, encoding: .utf8)

        let link = dir.appending(component: "link.jsonl", directoryHint: .notDirectory)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        var forwardSeen: [String] = []
        let offset = try JSONLStream.forEachLine(in: link, followSymlinks: true) { data in
            if let text = String(bytes: data, encoding: .utf8) {
                forwardSeen.append(text)
            }
            return true
        }
        XCTAssertEqual(forwardSeen, ["{\"id\":1}", "{\"id\":2}"])
        XCTAssertEqual(offset, UInt64(content.utf8.count))

        var reverseSeen: [String] = []
        try JSONLStream.forEachLineReversed(in: link, followSymlinks: true) { data in
            if let text = String(bytes: data, encoding: .utf8) {
                reverseSeen.append(text)
            }
            return false
        }
        XCTAssertEqual(reverseSeen, ["{\"id\":2}", "{\"id\":1}"])

        XCTAssertThrowsError(
            try JSONLStream.forEachLine(in: link, followSymlinks: false) { _ in true }
        ) { error in
            XCTAssertEqual(error as? JSONLStream.StreamError, .symlinkDisallowed)
        }
        XCTAssertThrowsError(
            try JSONLStream.forEachLineReversed(in: link, followSymlinks: false) { _ in false }
        ) { error in
            XCTAssertEqual(error as? JSONLStream.StreamError, .symlinkDisallowed)
        }
    }

    func testMaxTotalBytesEnforcesForwardBounds() throws {
        let dir = try makeTempDir()
        let file = dir.appending(component: "bounded-forward.jsonl", directoryHint: .notDirectory)
        let content = "{\"id\":1}\n{\"id\":2}\n{\"id\":3}\n"
        let byteCount = UInt64(content.utf8.count)
        try content.write(to: file, atomically: true, encoding: .utf8)

        var exactForward: [String] = []
        let consumed = try JSONLStream.forEachLine(
            in: file,
            chunkSize: 7,
            maxTotalBytes: byteCount
        ) { data in
            if let text = String(bytes: data, encoding: .utf8) {
                exactForward.append(text)
            }
            return true
        }
        XCTAssertEqual(exactForward, ["{\"id\":1}", "{\"id\":2}", "{\"id\":3}"])
        XCTAssertEqual(consumed, byteCount)

        XCTAssertThrowsError(
            try JSONLStream.forEachLine(
                in: file,
                chunkSize: 7,
                maxTotalBytes: byteCount - 1
            ) { _ in true }
        ) { error in
            XCTAssertEqual(error as? JSONLStream.StreamError, .maxTotalBytesExceeded(limit: byteCount - 1))
        }
    }

    func testMaxTotalBytesEnforcesReverseBoundsAndEarlyStop() throws {
        let dir = try makeTempDir()
        let file = dir.appending(component: "bounded-reverse.jsonl", directoryHint: .notDirectory)
        let content = "{\"id\":1}\n{\"id\":2}\n{\"id\":3}\n"
        let byteCount = UInt64(content.utf8.count)
        try content.write(to: file, atomically: true, encoding: .utf8)

        var exactReverse: [String] = []
        try JSONLStream.forEachLineReversed(
            in: file,
            chunkSize: 7,
            maxTotalBytes: byteCount
        ) { data in
            if let text = String(bytes: data, encoding: .utf8) {
                exactReverse.append(text)
            }
            return false
        }
        XCTAssertEqual(exactReverse, ["{\"id\":3}", "{\"id\":2}", "{\"id\":1}"])

        XCTAssertThrowsError(
            try JSONLStream.forEachLineReversed(
                in: file,
                chunkSize: 7,
                maxTotalBytes: byteCount - 1
            ) { _ in false }
        ) { error in
            XCTAssertEqual(error as? JSONLStream.StreamError, .maxTotalBytesExceeded(limit: byteCount - 1))
        }

        // Early stop within budget succeeds even when the whole file exceeds maxTotalBytes.
        var stoppedReverse: [String] = []
        try JSONLStream.forEachLineReversed(
            in: file,
            chunkSize: 10,
            maxTotalBytes: 12
        ) { data in
            if let text = String(bytes: data, encoding: .utf8) {
                stoppedReverse.append(text)
                return text == "{\"id\":3}"
            }
            return false
        }
        XCTAssertEqual(stoppedReverse, ["{\"id\":3}"])
    }

    func testOmpReaderSkipsFIFOAndDevZeroSymlinkAndReadsValidSession() throws {
        let root = try makeTempDir()
        let anchor = Date(timeIntervalSince1970: 1_760_000_000)
        let recent = anchor.addingTimeInterval(-30)

        let fifoSession = root.appending(component: "fifo-session.jsonl", directoryHint: .notDirectory)
        createFIFO(at: fifoSession)

        let zeroLink = root.appending(component: "zero-session.jsonl", directoryHint: .notDirectory)
        try FileManager.default.createSymbolicLink(
            at: zeroLink,
            withDestinationURL: URL(filePath: "/dev/zero")
        )

        let validSession = root.appending(component: "valid-session.jsonl", directoryHint: .notDirectory)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(identifier: "UTC")
        let stamp = formatter.string(from: recent)
        let usage = "\"usage\":{\"input\":10,\"output\":5}"
        let line = "{\"timestamp\":\"\(stamp)\",\"message\":{\"model\":\"claude-opus-5\",\(usage)}}\n"
        try Data(line.utf8).write(to: validSession)
        try FileManager.default.setAttributes(
            [.modificationDate: recent],
            ofItemAtPath: validSession.path(percentEncoded: false)
        )

        let start = Date()
        let reader = OmpReader(sessionRoot: root, now: { anchor })
        let summary = reader.summarySync()
        XCTAssertLessThan(Date().timeIntervalSince(start), 2.0)
        XCTAssertEqual(summary.liveModels, ["claude-opus-5"])
    }

    func testTranscriptTailParserSkipsFIFOAndDevZeroSymlink() throws {
        let dir = try makeTempDir()
        let fifoURL = dir.appending(component: "transcript-fifo.jsonl", directoryHint: .notDirectory)
        createFIFO(at: fifoURL)

        let zeroLink = dir.appending(component: "transcript-zero.jsonl", directoryHint: .notDirectory)
        try FileManager.default.createSymbolicLink(
            at: zeroLink,
            withDestinationURL: URL(filePath: "/dev/zero")
        )

        let dates = ReaderDateParsers()
        let window = TranscriptCacheWindow.current(using: dates, now: Date(timeIntervalSince1970: 1_760_000_000))
        let parser = TranscriptTailParser(dates: dates)

        let start = Date()
        XCTAssertNil(parser.parse(fifoURL, existing: nil, window: window) { _ in nil })
        XCTAssertNil(parser.parse(zeroLink, existing: nil, window: window) { _ in nil })
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.0)
    }
}
