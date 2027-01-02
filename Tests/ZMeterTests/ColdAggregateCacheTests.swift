import Foundation
import SQLite3
import XCTest
@testable import ZMeterCore

final class ColdAggregateCacheTests: XCTestCase {
    private struct TestEntry: Codable, Equatable {
        let value: Int
        let activitySec: Double
    }

    func testColdGenerationIgnoresHotOnlyUpdatesAndIncrementsOnColdSetAndLoad() {
        let baseNow = Date(timeIntervalSince1970: 1_760_000_000)
        let oldSec = baseNow.addingTimeInterval(-48 * 3600).timeIntervalSince1970
        let hotSec = baseNow.addingTimeInterval(-60).timeIntervalSince1970
        let activityDate: (TestEntry) -> Date? = { Date(timeIntervalSince1970: $0.activitySec) }

        var cache = PartitionedDictionaryCache<TestEntry>(coldThrottleInterval: 0)
        XCTAssertEqual(cache.coldGeneration, 0)

        cache.loadPartitioned(
            cold: ["c1": TestEntry(value: 1, activitySec: oldSec)],
            hot: ["h1": TestEntry(value: 10, activitySec: hotSec)]
        )
        let genAfterLoad = cache.coldGeneration
        XCTAssertGreaterThan(genAfterLoad, 0)

        cache.set(
            TestEntry(value: 11, activitySec: hotSec),
            forKey: "h1", wasCached: true, now: baseNow, activityDate: activityDate
        )
        cache.set(
            TestEntry(value: 12, activitySec: hotSec),
            forKey: "h2", wasCached: false, now: baseNow, activityDate: activityDate
        )
        XCTAssertEqual(cache.coldGeneration, genAfterLoad)

        XCTAssertTrue(cache.removeValue(forKey: "h2"))
        cache.set(
            TestEntry(value: 13, activitySec: hotSec),
            forKey: "h3", wasCached: false, now: baseNow, activityDate: activityDate
        )
        cache.prune(keeping: ["c1", "h1"])
        XCTAssertEqual(cache.coldGeneration, genAfterLoad)

        cache.set(
            TestEntry(value: 2, activitySec: oldSec),
            forKey: "c2", wasCached: false, now: baseNow, activityDate: activityDate
        )
        let genAfterColdInsert = cache.coldGeneration
        XCTAssertGreaterThan(genAfterColdInsert, genAfterLoad)

        cache.set(
            TestEntry(value: 20, activitySec: hotSec),
            forKey: "c2", wasCached: true, now: baseNow, activityDate: activityDate
        )
        XCTAssertGreaterThan(cache.coldGeneration, genAfterColdInsert)
    }

    func testColdGenerationIncrementsOnCompactionPruneRemoveLegacyReplaceAndRemoveAll() {
        let baseNow = Date(timeIntervalSince1970: 1_760_000_000)
        let oldSec = baseNow.addingTimeInterval(-48 * 3600).timeIntervalSince1970
        let hotSec = baseNow.addingTimeInterval(-60).timeIntervalSince1970
        let activityDate: (TestEntry) -> Date? = { Date(timeIntervalSince1970: $0.activitySec) }

        var cache = PartitionedDictionaryCache<TestEntry>(coldThrottleInterval: 0)
        cache.loadPartitioned(
            cold: ["c1": TestEntry(value: 1, activitySec: oldSec)],
            hot: ["h1": TestEntry(value: 10, activitySec: hotSec)]
        )
        let gen0 = cache.coldGeneration

        cache.compactStaleHot(
            now: baseNow.addingTimeInterval(48 * 3600),
            recentlyUpdated: [],
            activityDate: activityDate
        )
        let genAfterCompact = cache.coldGeneration
        XCTAssertGreaterThan(genAfterCompact, gen0)

        cache.prune(keeping: ["c1"])
        let genAfterPrune = cache.coldGeneration
        XCTAssertGreaterThan(genAfterPrune, genAfterCompact)

        XCTAssertTrue(cache.removeValue(forKey: "c1"))
        let genAfterRemove = cache.coldGeneration
        XCTAssertGreaterThan(genAfterRemove, genAfterPrune)

        cache.loadLegacy(
            ["l1": TestEntry(value: 5, activitySec: oldSec)],
            legacyName: "legacy.json", now: baseNow, activityDate: activityDate
        )
        let genAfterLegacy = cache.coldGeneration
        XCTAssertGreaterThan(genAfterLegacy, genAfterRemove)

        cache.replaceAll(["r1": TestEntry(value: 6, activitySec: oldSec)], now: baseNow, activityDate: activityDate)
        let genAfterReplace = cache.coldGeneration
        XCTAssertGreaterThan(genAfterReplace, genAfterLegacy)

        cache.removeAll()
        XCTAssertGreaterThan(cache.coldGeneration, genAfterReplace)
    }

    func testProjectSessionScannerColdAggregateEquivalenceAndZeroColdRebuildsOnHotUpdates() throws {
        let currentNow = Date(timeIntervalSince1970: 1_760_000_000)
        var currentTZ = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let fixture = try makeProjectScannerFixture(now: currentNow)
        fixture.scanner.nowProvider = { currentNow }
        fixture.scanner.timeZoneProvider = { currentTZ }

        let first = fixture.scanner.summarySync()
        XCTAssertEqual(fixture.scanner.coldSummaryRebuildCount, 1)
        XCTAssertEqual(first, fixture.scanner.fullReferenceSummary())

        try writeClaudeLine(
            at: currentNow, cwd: "/Users/dev/work/ZMeter", branch: "feat",
            tokens: (50, 25), to: fixture.hotFile, append: true
        )
        let second = fixture.scanner.summarySync()
        XCTAssertEqual(fixture.scanner.coldSummaryRebuildCount, 1)
        XCTAssertEqual(second, fixture.scanner.fullReferenceSummary())

        try FileManager.default.removeItem(at: fixture.coldFile)
        let third = fixture.scanner.summarySync(forceFullScan: true)
        XCTAssertEqual(fixture.scanner.coldSummaryRebuildCount, 2)
        XCTAssertEqual(third, fixture.scanner.fullReferenceSummary())

        currentTZ = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        let fourth = fixture.scanner.summarySync()
        XCTAssertEqual(fixture.scanner.coldSummaryRebuildCount, 3)
        XCTAssertEqual(fourth, fixture.scanner.fullReferenceSummary())
    }

    func testSessionIndexScannerColdMergeEquivalencePricingAndTimezoneInvalidation() throws {
        let currentNow = Date(timeIntervalSince1970: 1_760_000_000)
        var currentTZ = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let fixture = try makeSessionIndexFixture(now: currentNow)
        fixture.scanner.nowProvider = { currentNow }
        fixture.scanner.timeZoneProvider = { currentTZ }

        let baseResolver = LocalPricingResolver(customRates: [:])
        let first = fixture.scanner.scanSync(pricingResolver: baseResolver)
        XCTAssertEqual(fixture.scanner.coldSessionRebuildCount, 1)
        XCTAssertEqual(first, fixture.scanner.fullReferenceSessions())

        try writeClaudeLine(
            at: currentNow, cwd: "/Users/dev/work/C", branch: "dev",
            tokens: (40, 20), to: fixture.hotFile, append: true
        )
        let second = fixture.scanner.scanSync(pricingResolver: baseResolver)
        XCTAssertEqual(fixture.scanner.coldSessionRebuildCount, 1)
        XCTAssertEqual(second, fixture.scanner.fullReferenceSessions())

        let customRates = [
            "claude-sonnet-4-6": TokenPricingRate(
                inputPerMillionUSD: 9.0, outputPerMillionUSD: 18.0,
                cacheReadPerMillionUSD: 1.0, cacheWritePerMillionUSD: 2.0
            )
        ]
        let updatedResolver = LocalPricingResolver(customRates: customRates)
        let third = fixture.scanner.scanSync(pricingResolver: updatedResolver)
        XCTAssertEqual(fixture.scanner.coldSessionRebuildCount, 2)
        XCTAssertEqual(third, fixture.scanner.fullReferenceSessions())

        currentTZ = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let fourth = fixture.scanner.scanSync(pricingResolver: updatedResolver)
        XCTAssertEqual(fixture.scanner.coldSessionRebuildCount, 3)
        XCTAssertEqual(fourth, fixture.scanner.fullReferenceSessions())
    }
}

extension ColdAggregateCacheTests {
    private struct ProjectScannerFixture {
        let scanner: ProjectSessionScanner
        let coldFile: URL
        let hotFile: URL
    }

    private func makeProjectScannerFixture(
        now: Date
    ) throws -> ProjectScannerFixture {
        let tempDir = try makeTempDir()
        let claudeRoot = tempDir.appending(component: "claude", directoryHint: .isDirectory)
        let cacheDir = tempDir.appending(component: "cache", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: claudeRoot, withIntermediateDirectories: true)

        let coldFile = claudeRoot.appending(component: "cold-session.jsonl")
        let hotFile = claudeRoot.appending(component: "hot-session.jsonl")
        try writeClaudeLine(
            at: now.addingTimeInterval(-48 * 3600), cwd: "/Users/dev/work/ZMeter",
            branch: "main", tokens: (100, 50), to: coldFile
        )
        try writeClaudeLine(
            at: now.addingTimeInterval(-120), cwd: "/Users/dev/work/ZMeter",
            branch: "feat", tokens: (200, 80), to: hotFile
        )
        let scanner = ProjectSessionScanner(
            claudeRoots: [claudeRoot], ompRoots: [], codexRoots: [],
            cacheName: "proj-cold-agg.json", cacheDir: cacheDir, coldThrottleInterval: 0
        )
        return ProjectScannerFixture(scanner: scanner, coldFile: coldFile, hotFile: hotFile)
    }

    private func makeSessionIndexFixture(
        now: Date
    ) throws -> (scanner: SessionIndexScanner, hotFile: URL) {
        let tempDir = try makeTempDir()
        let claudeRoot = tempDir.appending(component: "claude", directoryHint: .isDirectory)
        let cacheDir = tempDir.appending(component: "cache", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: claudeRoot, withIntermediateDirectories: true)

        try writeClaudeLine(
            at: now.addingTimeInterval(-72 * 3600), cwd: "/Users/dev/work/A",
            branch: "main", tokens: (100, 50), to: claudeRoot.appending(component: "cold-1.jsonl")
        )
        try writeClaudeLine(
            at: now.addingTimeInterval(-48 * 3600), cwd: "/Users/dev/work/B",
            branch: "main", tokens: (120, 60), to: claudeRoot.appending(component: "cold-2.jsonl")
        )
        let hotFile = claudeRoot.appending(component: "hot-1.jsonl")
        try writeClaudeLine(
            at: now.addingTimeInterval(-120), cwd: "/Users/dev/work/C",
            branch: "dev", tokens: (200, 80), to: hotFile
        )
        let missingT3 = T3Reader(dbURL: tempDir.appending(component: "missing.sqlite"), cacheName: nil)
        let scanner = SessionIndexScanner(
            claudeRoots: [claudeRoot], ompRoots: [], codexRoots: [], t3Reader: missingT3,
            cacheName: "idx-cold-agg.json", cacheDir: cacheDir, coldThrottleInterval: 0
        )
        return (scanner, hotFile)
    }

    private func writeClaudeLine(
        at date: Date,
        cwd: String,
        branch: String,
        tokens: (Int, Int),
        to url: URL,
        append: Bool = false
    ) throws {
        let line = claudeProjectLine(at: date, cwd: cwd, branch: branch, input: tokens.0, output: tokens.1) + "\n"
        if append {
            try appendText(line, to: url)
        } else {
            try Data(line.utf8).write(to: url)
        }
        try setMtime(date, on: url)
    }

    func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "ColdAggTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func setMtime(_ date: Date, on url: URL) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: date],
            ofItemAtPath: url.path(percentEncoded: false)
        )
    }

    func appendText(_ text: String, to url: URL) throws {
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
    }

    func utcISOString(for date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date)
    }

    func claudeProjectLine(at date: Date, cwd: String, branch: String, input: Int, output: Int) -> String {
        let iso = utcISOString(for: date)
        return "{\"timestamp\":\"\(iso)\",\"cwd\":\"\(cwd)\",\"gitBranch\":\"\(branch)\"," +
            "\"message\":{\"model\":\"claude-sonnet-4-6\"," +
            "\"usage\":{\"input_tokens\":\(input),\"output_tokens\":\(output)}}}"
    }
}
