import CryptoKit
import Foundation
import XCTest
@testable import ZMeterCore

final class ScannerWarmPathTests: XCTestCase {
    let anchor = Date(timeIntervalSince1970: 1_798_452_000)

    func testSHA256HexMatchesReferenceDigests() {
        XCTAssertEqual(
            ProjectPathSanitizer.sha256Hex(""),
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        )
        XCTAssertEqual(
            ProjectPathSanitizer.sha256Hex("abc"),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )

        let samples = [
            "/Users/alice/work/ZMeter/session-001.jsonl",
            "/Users/开发者/项目/测试-日志.jsonl",
            String(repeating: "segment/", count: 64) + "rollout.jsonl"
        ]
        for sample in samples {
            let actual = ProjectPathSanitizer.sha256Hex(sample)
            XCTAssertEqual(actual, referenceSHA256Hex(sample))
            XCTAssertEqual(actual.count, 64)
        }
    }

    func testProjectSessionScannerWarmIdleAndHotTailAppendWithUnchangedDirMtime() throws {
        let fixture = try makeProjectFixture()
        let scanner = makeProjectScanner(claudeRoot: fixture.claudeRoot, cacheDir: fixture.cacheDir)
        scanner.nowProvider = { self.anchor }
        scanner.timeZoneProvider = { TimeZone(identifier: "UTC") ?? .current }

        let first = scanner.summarySync()
        XCTAssertEqual(scanner.lastScanStats.filesParsed, 2)
        XCTAssertEqual(scanner.lastScanStats.summaryRebuilds, 1)
        XCTAssertEqual(scanner.summaryRebuildCount, 1)

        let idle = scanner.summarySync()
        XCTAssertEqual(idle, first)
        XCTAssertEqual(idle.revision, first.revision)
        XCTAssertEqual(scanner.lastScanStats.directoriesVisited, 0)
        XCTAssertEqual(scanner.lastScanStats.hotPathsRestatted, 1)
        XCTAssertEqual(scanner.lastScanStats.filesStatted, 1)
        XCTAssertEqual(scanner.lastScanStats.cacheHits, 1)
        XCTAssertEqual(scanner.lastScanStats.summaryRebuilds, 0)
        XCTAssertEqual(scanner.summaryRebuildCount, 1)

        let appendTime = anchor.addingTimeInterval(-30)
        try appendText(
            makeProjectClaudeLine(timestamp: "2026-12-28T09:59:30Z", cwd: "/Users/secret/src/hot", input: 400),
            to: fixture.hotFile,
            mtime: appendTime
        )
        try setMtime(fixture.hotTime, for: fixture.hotDir)
        try setMtime(fixture.hotTime, for: fixture.claudeRoot)

        let afterAppend = scanner.summarySync()
        XCTAssertEqual(scanner.lastScanStats.directoriesVisited, 0)
        XCTAssertEqual(scanner.lastScanStats.tailAppends, 1)
        XCTAssertEqual(scanner.lastScanStats.summaryRebuilds, 1)
        XCTAssertEqual(scanner.summaryRebuildCount, 2)
        XCTAssertGreaterThan(afterAppend.revision, first.revision)

        let coldStart = makeProjectScanner(claudeRoot: fixture.claudeRoot, cacheDir: nil)
        coldStart.nowProvider = { self.anchor }
        coldStart.timeZoneProvider = { TimeZone(identifier: "UTC") ?? .current }
        XCTAssertEqual(afterAppend, coldStart.summarySync())
        try assertZeroPIICache(in: fixture.cacheDir, forbidden: ["secret", "hot.jsonl", "cold.jsonl"])
    }

    func testProjectSessionScannerSubdirectoryCreateDeleteAndColdSweep() throws {
        let fixture = try makeProjectFixture()
        var currentNow = anchor
        let scanner = ProjectSessionScanner(
            claudeRoots: [fixture.claudeRoot],
            ompRoots: [],
            codexRoots: [],
            cacheName: nil,
            coldReconciliationInterval: 600
        )
        scanner.nowProvider = { currentNow }
        scanner.timeZoneProvider = { TimeZone(identifier: "UTC") ?? .current }

        let initial = scanner.summarySync()
        let addedFile = fixture.coldDir.appending(component: "added.jsonl")
        let addTime = anchor.addingTimeInterval(-20)
        try writeText(
            makeProjectClaudeLine(timestamp: "2026-12-28T09:59:40Z", cwd: "/Users/secret/src/added", input: 250),
            to: addedFile,
            mtime: addTime
        )
        try setMtime(addTime, for: fixture.coldDir)

        let afterAdd = scanner.summarySync()
        XCTAssertEqual(scanner.lastScanStats.directoriesVisited, 1)
        XCTAssertEqual(scanner.lastScanStats.filesParsed, 1)
        XCTAssertEqual(afterAdd.identities.count, 3)

        try FileManager.default.removeItem(at: addedFile)
        try setMtime(anchor.addingTimeInterval(-10), for: fixture.coldDir)
        let afterDelete = scanner.summarySync()
        XCTAssertEqual(scanner.lastScanStats.directoriesVisited, 1)
        XCTAssertEqual(afterDelete, initial)

        try appendText(
            makeProjectClaudeLine(timestamp: "2026-12-28T09:59:55Z", cwd: "/Users/secret/src/cold", input: 300),
            to: fixture.coldFile,
            mtime: anchor.addingTimeInterval(-5)
        )
        try setMtime(anchor.addingTimeInterval(-10), for: fixture.coldDir)

        currentNow = anchor.addingTimeInterval(60)
        XCTAssertEqual(scanner.summarySync(), afterDelete)
        XCTAssertEqual(scanner.lastScanStats.coldReconciliationSweeps, 0)
        XCTAssertEqual(scanner.lastScanStats.summaryRebuilds, 0)

        currentNow = anchor.addingTimeInterval(700)
        let afterSweep = scanner.summarySync()
        XCTAssertEqual(scanner.lastScanStats.coldReconciliationSweeps, 1)
        XCTAssertEqual(scanner.lastScanStats.tailAppends, 1)
        XCTAssertEqual(scanner.lastScanStats.summaryRebuilds, 1)

        let forced = scanner.summarySync(forceFullScan: true)
        XCTAssertEqual(scanner.lastScanStats.coldReconciliationSweeps, 1)
        XCTAssertEqual(forced, afterSweep)
    }

    func testSessionIndexScannerWarmIdleMemoizationAndInvalidations() throws {
        let fixture = try makeSessionIndexFixture()
        var currentNow = anchor
        let scanner = SessionIndexScanner(
            claudeRoots: [fixture.claudeRoot],
            ompRoots: [],
            codexRoots: [],
            t3Reader: T3Reader(dbURL: fixture.t3DB, cacheName: nil),
            cacheName: "warm-sessions.json",
            cacheDir: fixture.cacheDir,
            coldThrottleInterval: 0,
            coldReconciliationInterval: 600
        )
        scanner.nowProvider = { currentNow }
        scanner.timeZoneProvider = { TimeZone(identifier: "UTC") ?? .current }

        let first = scanner.scanSync()
        XCTAssertEqual(first.count, 3)
        XCTAssertEqual(scanner.lastScanStats.indexRebuilds, 1)
        XCTAssertEqual(scanner.sessionRebuildCount, 1)

        let idle = scanner.scanSync()
        XCTAssertEqual(idle, first)
        XCTAssertEqual(scanner.lastScanStats.directoriesVisited, 0)
        XCTAssertEqual(scanner.lastScanStats.hotPathsRestatted, 1)
        XCTAssertEqual(scanner.lastScanStats.filesStatted, 1)
        XCTAssertEqual(scanner.lastScanStats.sqliteOpened, 0)
        XCTAssertEqual(scanner.lastScanStats.indexRebuilds, 0)
        XCTAssertEqual(scanner.sessionRebuildCount, 1)

        try appendText(
            makeIndexedClaudeLine(timestamp: "2026-12-28T09:59:30Z", input: 600, output: 150),
            to: fixture.hotFile,
            mtime: anchor.addingTimeInterval(-30)
        )
        try setMtime(fixture.hotTime, for: fixture.hotDir)
        try setMtime(fixture.hotTime, for: fixture.claudeRoot)

        let afterAppend = scanner.scanSync()
        XCTAssertEqual(scanner.lastScanStats.directoriesVisited, 0)
        XCTAssertEqual(scanner.lastScanStats.tailAppends, 1)
        XCTAssertEqual(scanner.lastScanStats.indexRebuilds, 1)
        XCTAssertEqual(scanner.sessionRebuildCount, 2)
        XCTAssertNotNil(afterAppend.first { $0.agentID == "claude" && $0.turnCount == 2 })

        try FileManager.default.removeItem(at: fixture.t3DB)
        XCTAssertEqual(scanner.scanSync().count, 2)
        XCTAssertEqual(scanner.lastScanStats.indexRebuilds, 1)
        _ = scanner.scanSync()
        XCTAssertEqual(scanner.lastScanStats.indexRebuilds, 0)

        currentNow = anchor.addingTimeInterval(700)
        _ = scanner.scanSync()
        XCTAssertEqual(scanner.lastScanStats.coldReconciliationSweeps, 1)
        XCTAssertGreaterThan(scanner.lastScanStats.directoriesVisited, 0)
    }

    func testWarmRefreshReducesWorkAcrossManyColdSubdirectories() throws {
        let root = try makeTempDir()
        let claudeRoot = try makeManyColdSubdirectoriesFixture(in: root, coldCount: 24)

        let projectScanner = ProjectSessionScanner(
            claudeRoots: [claudeRoot],
            ompRoots: [],
            codexRoots: [],
            cacheName: nil,
            coldReconciliationInterval: 3600
        )
        projectScanner.nowProvider = { self.anchor }
        projectScanner.timeZoneProvider = { TimeZone(identifier: "UTC") ?? .current }

        _ = projectScanner.summarySync()
        XCTAssertEqual(projectScanner.lastScanStats.filesStatted, 25)
        XCTAssertGreaterThanOrEqual(projectScanner.lastScanStats.directoriesVisited, 25)
        XCTAssertEqual(projectScanner.lastScanStats.summaryRebuilds, 1)

        _ = projectScanner.summarySync()
        XCTAssertEqual(projectScanner.lastScanStats.directoriesVisited, 0)
        XCTAssertEqual(projectScanner.lastScanStats.filesStatted, 1)
        XCTAssertEqual(projectScanner.lastScanStats.hotPathsRestatted, 1)
        XCTAssertEqual(projectScanner.lastScanStats.summaryRebuilds, 0)

        let indexScanner = SessionIndexScanner(
            claudeRoots: [claudeRoot],
            ompRoots: [],
            codexRoots: [],
            t3Reader: T3Reader(dbURL: root.appending(component: "missing.sqlite"), cacheName: nil),
            cacheName: nil,
            coldReconciliationInterval: 3600
        )
        indexScanner.nowProvider = { self.anchor }
        indexScanner.timeZoneProvider = { TimeZone(identifier: "UTC") ?? .current }

        _ = indexScanner.scanSync()
        XCTAssertEqual(indexScanner.lastScanStats.filesStatted, 25)
        XCTAssertGreaterThanOrEqual(indexScanner.lastScanStats.directoriesVisited, 25)
        XCTAssertEqual(indexScanner.lastScanStats.indexRebuilds, 1)

        _ = indexScanner.scanSync()
        XCTAssertEqual(indexScanner.lastScanStats.directoriesVisited, 0)
        XCTAssertEqual(indexScanner.lastScanStats.filesStatted, 1)
        XCTAssertEqual(indexScanner.lastScanStats.hotPathsRestatted, 1)
        XCTAssertEqual(indexScanner.lastScanStats.indexRebuilds, 0)
    }
}
