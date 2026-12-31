#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif
import Foundation
import XCTest
@testable import ZMeterCore
import ZMeterShared

final class BoundedFileReaderTests: XCTestCase {
    private struct SampleCachePayload: Codable, Equatable {
        let label: String
        let count: Int
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "BoundedFileReaderTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func createSparseFile(at url: URL, size: Int64) throws {
        let path = url.path(percentEncoded: false)
        let fileDescriptor = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        XCTAssertGreaterThanOrEqual(fileDescriptor, 0)
        defer { close(fileDescriptor) }
        XCTAssertEqual(ftruncate(fileDescriptor, off_t(size)), 0)
    }

    private func createFIFO(at url: URL) throws {
        let path = url.path(percentEncoded: false)
        XCTAssertEqual(mkfifo(path, 0o600), 0)
    }

    func testReadDataUnderExactAndOverLimit() throws {
        let dir = try makeTempDir()
        let fileURL = dir.appending(component: "payload.bin", directoryHint: .notDirectory)
        let payload = Data("0123456789".utf8)
        try payload.write(to: fileURL)

        XCTAssertEqual(BoundedFileReader.readData(at: fileURL, maxBytes: 16, chunkSize: 4), payload)
        XCTAssertEqual(BoundedFileReader.readData(at: fileURL, maxBytes: 10, chunkSize: 4), payload)
        XCTAssertNil(BoundedFileReader.readData(at: fileURL, maxBytes: 9, chunkSize: 4))
        XCTAssertNil(BoundedFileReader.readData(at: fileURL, maxBytes: -1))

        let emptyURL = dir.appending(component: "empty.bin", directoryHint: .notDirectory)
        try Data().write(to: emptyURL)
        XCTAssertEqual(BoundedFileReader.readData(at: emptyURL, maxBytes: 0), Data())

        let missingURL = dir.appending(component: "missing.bin", directoryHint: .notDirectory)
        XCTAssertNil(BoundedFileReader.readData(at: missingURL, maxBytes: 64))
    }

    func testReadDataRejectsHugeSparseFileWithoutFullAllocation() throws {
        let dir = try makeTempDir()
        let sparseURL = dir.appending(component: "huge-sparse.bin", directoryHint: .notDirectory)
        let twoGiB: Int64 = 2 * 1024 * 1024 * 1024
        try createSparseFile(at: sparseURL, size: twoGiB)

        let start = Date()
        XCTAssertNil(BoundedFileReader.readData(at: sparseURL, maxBytes: 1024))
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.0)
    }

    func testReadDataRejectsNonRegularFilesWithoutBlocking() throws {
        let dir = try makeTempDir()
        XCTAssertNil(BoundedFileReader.readData(at: dir, maxBytes: 1024))

        let fifoURL = dir.appending(component: "test.fifo", directoryHint: .notDirectory)
        try createFIFO(at: fifoURL)
        let start = Date()
        XCTAssertNil(BoundedFileReader.readData(at: fifoURL, maxBytes: 1024))
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.0)

        let devNullURL = URL(filePath: "/dev/null")
        XCTAssertNil(BoundedFileReader.readData(at: devNullURL, maxBytes: 1024))
    }

    func testReadDataSymlinkHandling() throws {
        let dir = try makeTempDir()
        let targetURL = dir.appending(component: "target.txt", directoryHint: .notDirectory)
        let payload = Data("hello-symlink".utf8)
        try payload.write(to: targetURL)

        let fileLinkURL = dir.appending(component: "link-to-file.txt", directoryHint: .notDirectory)
        try FileManager.default.createSymbolicLink(at: fileLinkURL, withDestinationURL: targetURL)

        XCTAssertEqual(BoundedFileReader.readData(at: fileLinkURL, maxBytes: 64, followSymlinks: true), payload)
        XCTAssertNil(BoundedFileReader.readData(at: fileLinkURL, maxBytes: 64, followSymlinks: false))

        let fifoURL = dir.appending(component: "target.fifo", directoryHint: .notDirectory)
        try createFIFO(at: fifoURL)
        let fifoLinkURL = dir.appending(component: "link-to-fifo", directoryHint: .notDirectory)
        try FileManager.default.createSymbolicLink(at: fifoLinkURL, withDestinationURL: fifoURL)
        XCTAssertNil(BoundedFileReader.readData(at: fifoLinkURL, maxBytes: 64, followSymlinks: true))
    }

    func testSnapshotCacheRejectsOversizedAndNonRegularFiles() throws {
        let dir = try makeTempDir()
        let cacheURL = dir.appending(component: "snapshot.json", directoryHint: .notDirectory)
        let cache = SnapshotCache(cacheURL: cacheURL)
        let snapshot = CachedSnapshot(generatedAt: Date(timeIntervalSince1970: 1_760_000_000))

        try cache.write(snapshot)
        XCTAssertEqual(cache.read(), snapshot)
        XCTAssertNil(cache.read(maxBytes: 16))

        try createSparseFile(at: cacheURL, size: Int64(SnapshotCache.maxCacheBytes + 1))
        XCTAssertNil(cache.read())

        let fifoURL = dir.appending(component: "snapshot.fifo", directoryHint: .notDirectory)
        try createFIFO(at: fifoURL)
        let fifoCache = SnapshotCache(cacheURL: fifoURL)
        XCTAssertNil(fifoCache.read())
    }

    func testWidgetSnapshotStoreRejectsOversizedAndNonRegularFiles() throws {
        let dir = try makeTempDir()
        let fileURL = dir.appending(component: "widget-snapshot.json", directoryHint: .notDirectory)
        let store = WidgetSnapshotStore(fileURL: fileURL)
        let snapshot = WidgetSnapshot(
            generatedAt: Date(timeIntervalSince1970: 1_760_000_000),
            tokenTotals: WidgetTokenTotals(todayTokens: 100, weekTokens: 500),
            quotas: [],
            displaySettings: .default
        )

        XCTAssertTrue(store.save(snapshot))
        XCTAssertEqual(store.load(), snapshot)
        XCTAssertNil(store.load(maxBytes: 16))

        try createSparseFile(at: fileURL, size: Int64(WidgetSnapshotStore.maxSnapshotBytes + 1))
        XCTAssertNil(store.load())

        let fifoURL = dir.appending(component: "widget.fifo", directoryHint: .notDirectory)
        try createFIFO(at: fifoURL)
        let fifoStore = WidgetSnapshotStore(fileURL: fifoURL)
        XCTAssertNil(fifoStore.load())
    }

    func testReaderDiskCacheRejectsOversizedAndNonRegularFiles() throws {
        let dir = try makeTempDir()
        let name = "reader-cache.json"
        let fileURL = dir.appending(component: name, directoryHint: .notDirectory)
        let expected = SampleCachePayload(label: "ok", count: 42)
        try JSONEncoder().encode(expected).write(to: fileURL)

        XCTAssertEqual(ReaderDiskCache.load(SampleCachePayload.self, name: name, in: dir), expected)
        XCTAssertNil(ReaderDiskCache.load(SampleCachePayload.self, name: name, in: dir, maxBytes: 4))

        try createSparseFile(at: fileURL, size: Int64(ReaderDiskCache.maxCacheBytes + 1))
        XCTAssertNil(ReaderDiskCache.load(SampleCachePayload.self, name: name, in: dir))

        let fifoName = "reader-cache.fifo"
        try createFIFO(at: dir.appending(component: fifoName, directoryHint: .notDirectory))
        XCTAssertNil(ReaderDiskCache.load(SampleCachePayload.self, name: fifoName, in: dir))
    }

    func testReadDataFromOffsetAndMetadata() throws {
        let dir = try makeTempDir()
        let fileURL = dir.appending(component: "tail.log", directoryHint: .notDirectory)
        let payload = Data("0123456789abcdef".utf8)
        try payload.write(to: fileURL)

        let metadata = try XCTUnwrap(BoundedFileReader.readMetadata(at: fileURL, followSymlinks: false))
        XCTAssertEqual(metadata.size, Int64(payload.count))

        let full = try XCTUnwrap(
            BoundedFileReader.readData(at: fileURL, fromOffset: 0, maxBytes: 64, followSymlinks: false, chunkSize: 5)
        )
        XCTAssertEqual(full.data, payload)
        XCTAssertEqual(full.metadata, metadata)
        XCTAssertEqual(full.offset, 0)

        let tail = try XCTUnwrap(
            BoundedFileReader.readData(at: fileURL, fromOffset: 10, maxBytes: 64, followSymlinks: false, chunkSize: 4)
        )
        XCTAssertEqual(tail.data, Data("abcdef".utf8))
        XCTAssertEqual(tail.offset, 10)

        let atEOF = try XCTUnwrap(
            BoundedFileReader.readData(
                at: fileURL,
                fromOffset: Int64(payload.count),
                maxBytes: 64,
                followSymlinks: false
            )
        )
        XCTAssertEqual(atEOF.data, Data())

        XCTAssertNil(BoundedFileReader.readData(at: fileURL, fromOffset: -1, maxBytes: 64, followSymlinks: false))
        XCTAssertNil(
            BoundedFileReader.readData(
                at: fileURL,
                fromOffset: Int64(payload.count + 1),
                maxBytes: 64,
                followSymlinks: false
            )
        )
        XCTAssertNil(BoundedFileReader.readData(at: fileURL, fromOffset: 0, maxBytes: 15, followSymlinks: false))
    }

    func testReadDataFromOffsetRejectsSymlinksNonRegularAndOversized() throws {
        let dir = try makeTempDir()
        let targetURL = dir.appending(component: "target.log", directoryHint: .notDirectory)
        try Data("hello".utf8).write(to: targetURL)

        let linkURL = dir.appending(component: "link.log", directoryHint: .notDirectory)
        try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: targetURL)
        XCTAssertNil(BoundedFileReader.readMetadata(at: linkURL, followSymlinks: false))
        XCTAssertNil(BoundedFileReader.readData(at: linkURL, fromOffset: 0, maxBytes: 64, followSymlinks: false))

        let fifoURL = dir.appending(component: "pipe.fifo", directoryHint: .notDirectory)
        try createFIFO(at: fifoURL)
        XCTAssertNil(BoundedFileReader.readMetadata(at: fifoURL, followSymlinks: false))
        XCTAssertNil(BoundedFileReader.readData(at: fifoURL, fromOffset: 0, maxBytes: 64, followSymlinks: false))
        XCTAssertNil(BoundedFileReader.readMetadata(at: dir, followSymlinks: false))

        let sparseURL = dir.appending(component: "oversized.log", directoryHint: .notDirectory)
        try createSparseFile(at: sparseURL, size: Int64(LocalRuntimeLogParser.maxLogFileBytes + 1))
        XCTAssertNil(
            BoundedFileReader.readData(
                at: sparseURL,
                fromOffset: 0,
                maxBytes: LocalRuntimeLogParser.maxLogFileBytes,
                followSymlinks: false
            )
        )
    }
}
