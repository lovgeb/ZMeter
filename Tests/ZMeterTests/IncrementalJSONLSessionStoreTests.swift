import Foundation
import XCTest
@testable import ZMeterCore

final class IncrementalJSONLSessionStoreTests: XCTestCase {
    fileprivate struct MockEntry: IncrementalSessionCacheEntry, Codable, Equatable {
        var mtime: Double
        var size: Int
        var offset: UInt64
        var lastTimestamp: Double?
        var tag: String
        var parseCount: Int

        var activityTimestamp: Double? { lastTimestamp }
    }

    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-session-store-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testDefaultRootsMatchSharedConventions() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        XCTAssertEqual(
            SessionFileDiscovery.claudeRoots(custom: nil),
            [
                home.appending(path: ".claude/projects", directoryHint: .isDirectory),
                home.appending(path: ".config/claude/projects", directoryHint: .isDirectory)
            ]
        )
        XCTAssertEqual(SessionFileDiscovery.ompRoots(custom: nil), [OmpReader.defaultSessionRoot])
        XCTAssertEqual(
            SessionFileDiscovery.codexRoots(custom: nil),
            [home.appending(path: ".codex/sessions", directoryHint: .isDirectory)]
        )
    }

    func testSyncHandlesCacheHitsAndTailAppendsAcrossRestarts() throws {
        let fixture = try makeFixtureFile()
        let fixedNow = Date(timeIntervalSince1970: 1_798_452_000)
        var store = makeStore(cacheDir: fixture.cacheDir)
        let initialFiles = SessionFileDiscovery.collectJSONLFiles(sources: [([fixture.root], "claude")])
        XCTAssertEqual(initialFiles.count, 1)

        let first = store.sync(
            files: initialFiles,
            request: IncrementalSessionSyncRequest(now: fixedNow, timeZoneID: "UTC", forceFullScan: false)
        ) { file, existing in
            self.makeEntry(for: file, now: fixedNow, tag: "v1", parseCount: (existing?.parseCount ?? 0) + 1)
        }
        XCTAssertEqual(first.filesStatted, 1)
        XCTAssertEqual(first.filesParsed, 1)
        XCTAssertEqual(first.cacheHits, 0)
        XCTAssertTrue(first.didChange)

        var restarted = makeStore(cacheDir: fixture.cacheDir)
        let second = restarted.sync(
            files: initialFiles,
            request: IncrementalSessionSyncRequest(now: fixedNow, timeZoneID: "UTC", forceFullScan: false)
        ) { _, _ in
            XCTFail("Expected cache hit on unchanged file")
            return nil
        }
        XCTAssertEqual(second.cacheHits, 1)
        XCTAssertEqual(second.filesParsed, 0)
        XCTAssertFalse(second.didChange)

        try appendText("{\"line\":2}\n", to: fixture.file)
        let grownFiles = SessionFileDiscovery.collectJSONLFiles(sources: [([fixture.root], "claude")])
        let third = restarted.sync(
            files: grownFiles,
            request: IncrementalSessionSyncRequest(now: fixedNow, timeZoneID: "UTC", forceFullScan: false)
        ) { file, existing in
            XCTAssertNotNil(existing)
            return self.makeEntry(for: file, now: fixedNow, tag: "v1", parseCount: (existing?.parseCount ?? 0) + 1)
        }
        XCTAssertEqual(third.tailAppends, 1)
        XCTAssertEqual(third.filesParsed, 0)
        XCTAssertTrue(third.didChange)
    }

    func testSyncHandlesCanReuseTimeZoneChangeAndPruning() throws {
        let fixture = try makeFixtureFile()
        let fixedNow = Date(timeIntervalSince1970: 1_798_452_000)
        var store = makeStore(cacheDir: fixture.cacheDir)
        let files = SessionFileDiscovery.collectJSONLFiles(sources: [([fixture.root], "claude")])

        _ = store.sync(
            files: files,
            request: IncrementalSessionSyncRequest(now: fixedNow, timeZoneID: "UTC", forceFullScan: false)
        ) { file, _ in
            self.makeEntry(for: file, now: fixedNow, tag: "v1", parseCount: 1)
        }

        let invalidated = store.sync(
            files: files,
            request: IncrementalSessionSyncRequest(now: fixedNow, timeZoneID: "UTC", forceFullScan: false),
            canReuse: { $0.tag == "v2" },
            parse: { file, existing in
                XCTAssertNil(existing)
                return self.makeEntry(for: file, now: fixedNow, tag: "v2", parseCount: 1)
            }
        )
        XCTAssertEqual(invalidated.filesParsed, 1)
        XCTAssertEqual(invalidated.cacheHits, 0)

        let tzChange = store.sync(
            files: files,
            request: IncrementalSessionSyncRequest(now: fixedNow, timeZoneID: "Asia/Shanghai", forceFullScan: false)
        ) { file, existing in
            XCTAssertNil(existing)
            return self.makeEntry(for: file, now: fixedNow, tag: "v2", parseCount: 1)
        }
        XCTAssertTrue(tzChange.timeZoneChanged)
        XCTAssertEqual(tzChange.filesParsed, 1)
        XCTAssertTrue(tzChange.didChange)

        try FileManager.default.removeItem(at: fixture.file)
        let afterDelete = store.sync(
            files: SessionFileDiscovery.collectJSONLFiles(sources: [([fixture.root], "claude")]),
            request: IncrementalSessionSyncRequest(now: fixedNow, timeZoneID: "Asia/Shanghai", forceFullScan: false)
        ) { _, _ in nil }
        XCTAssertEqual(afterDelete.filesStatted, 0)
        XCTAssertTrue(afterDelete.didChange)
        XCTAssertEqual(store.count, 0)
    }
}

private extension IncrementalJSONLSessionStoreTests {
    struct Fixture {
        let root: URL
        let cacheDir: URL
        let file: URL
    }

    func makeFixtureFile() throws -> Fixture {
        let root = tempDir.appending(component: "sessions", directoryHint: .isDirectory)
        let cacheDir = tempDir.appending(component: "cache", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        let fileA = root.appending(component: "a.jsonl")
        try Data("{\"line\":1}\n".utf8).write(to: fileA)
        try Data("ignored".utf8).write(to: root.appending(component: "notes.txt"))
        return Fixture(root: root, cacheDir: cacheDir, file: fileA)
    }

    private func makeStore(cacheDir: URL) -> IncrementalJSONLSessionStore<MockEntry> {
        IncrementalJSONLSessionStore(
            cacheName: "store-test.json",
            cacheDir: cacheDir,
            coldThrottleInterval: 0
        )
    }

    private func makeEntry(
        for file: DiscoveredSessionFile<String>,
        now: Date,
        tag: String,
        parseCount: Int
    ) -> MockEntry {
        MockEntry(
            mtime: file.mtime.timeIntervalSince1970,
            size: file.size,
            offset: UInt64(file.size),
            lastTimestamp: now.timeIntervalSince1970,
            tag: tag,
            parseCount: parseCount
        )
    }

    func appendText(_ text: String, to fileURL: URL) throws {
        let handle = try FileHandle(forWritingTo: fileURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
    }
}
