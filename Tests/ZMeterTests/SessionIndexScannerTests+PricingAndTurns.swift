import Foundation
import SQLite3
import XCTest
@testable import ZMeterCore

final class SessionIndexPricingAndTurnsTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-session-pricing-turns-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testPricingFingerprintIsDeterministicAndSensitiveToAllInputs() {
        let rateA = TokenPricingRate(
            inputPerMillionUSD: 3.0,
            outputPerMillionUSD: 15.0,
            cacheReadPerMillionUSD: 0.3,
            cacheWritePerMillionUSD: 3.75
        )
        let rateB = TokenPricingRate(inputPerMillionUSD: 1.0, outputPerMillionUSD: 5.0)

        let resolver1 = LocalPricingResolver(
            customRates: ["model-a": rateA, "model-b": rateB],
            autoPriceLocalModels: true,
            overlayStatus: .loaded(count: 2, skippedCount: 0),
            useBundledFallback: true
        )
        let resolver2 = LocalPricingResolver(
            customRates: ["model-b": rateB, "model-a": rateA],
            autoPriceLocalModels: true,
            overlayStatus: .missing,
            useBundledFallback: true
        )
        XCTAssertEqual(resolver1.pricingFingerprint, resolver2.pricingFingerprint)
        XCTAssertEqual(resolver1.pricingFingerprint.count, 64)

        let toggledLocal = LocalPricingResolver(
            customRates: ["model-a": rateA, "model-b": rateB],
            autoPriceLocalModels: false,
            useBundledFallback: true
        )
        XCTAssertNotEqual(resolver1.pricingFingerprint, toggledLocal.pricingFingerprint)

        let toggledBundled = LocalPricingResolver(
            customRates: ["model-a": rateA, "model-b": rateB],
            autoPriceLocalModels: true,
            useBundledFallback: false
        )
        XCTAssertNotEqual(resolver1.pricingFingerprint, toggledBundled.pricingFingerprint)

        let editedRate = LocalPricingResolver(
            customRates: [
                "model-a": TokenPricingRate(inputPerMillionUSD: 6.0, outputPerMillionUSD: 15.0),
                "model-b": rateB
            ],
            autoPriceLocalModels: true,
            useBundledFallback: true
        )
        XCTAssertNotEqual(resolver1.pricingFingerprint, editedRate.pricingFingerprint)
    }

    func testJSONLCacheInvalidatesOnPricingChangesAndAvoidsStaleTailAppend() throws {
        let claudeRoot = tempDir.appending(component: "claude", directoryHint: .isDirectory)
        let cacheDir = tempDir.appending(component: "cache", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: claudeRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        let sessionFile = claudeRoot.appending(component: "pricing.jsonl")
        let firstLine = makeUnpricedClaudeTurnLine(
            timestamp: "2026-12-28T10:00:00Z",
            model: "qwen3-coder",
            input: 1_000_000,
            output: 0
        )
        try Data((firstLine + "\n").utf8).write(to: sessionFile)

        let scanner = makeScanner(claudeRoot: claudeRoot, cacheDir: cacheDir)
        let autoZeroResolver = LocalPricingResolver(autoPriceLocalModels: true)

        let initial = scanner.scanSync(pricingResolver: autoZeroResolver)
        XCTAssertEqual(scanner.lastScanStats.filesParsed, 1)
        XCTAssertEqual(initial.first?.estimatedCostUSD ?? -1, 0.0, accuracy: 0.0001)

        // Matching pricing fingerprint reuses disk/memory cache.
        _ = scanner.scanSync(pricingResolver: autoZeroResolver)
        XCTAssertEqual(scanner.lastScanStats.cacheHits, 1)
        XCTAssertEqual(scanner.lastScanStats.filesParsed, 0)

        // Custom pricing change invalidates cached JSONL entry without manual refresh.
        let customResolver = LocalPricingResolver(
            customRates: ["qwen3-coder": TokenPricingRate(inputPerMillionUSD: 4.5, outputPerMillionUSD: 9.0)],
            autoPriceLocalModels: true
        )
        let repriced = scanner.scanSync(pricingResolver: customResolver)
        XCTAssertEqual(scanner.lastScanStats.filesParsed, 1)
        XCTAssertEqual(scanner.lastScanStats.cacheHits, 0)
        XCTAssertEqual(repriced.first?.estimatedCostUSD ?? -1, 4.5, accuracy: 0.0001)

        // Simultaneous file growth + pricing change performs a full reparse (not a stale tail-append).
        let secondLine = makeUnpricedClaudeTurnLine(
            timestamp: "2026-12-28T10:05:00Z",
            model: "qwen3-coder",
            input: 1_000_000,
            output: 0
        )
        try appendLine(secondLine + "\n", to: sessionFile)

        let updatedResolver = LocalPricingResolver(
            customRates: ["qwen3-coder": TokenPricingRate(inputPerMillionUSD: 10.0, outputPerMillionUSD: 20.0)],
            autoPriceLocalModels: false
        )
        let reparsed = scanner.scanSync(pricingResolver: updatedResolver)
        XCTAssertEqual(scanner.lastScanStats.filesParsed, 1)
        XCTAssertEqual(scanner.lastScanStats.tailAppends, 0)
        XCTAssertEqual(reparsed.first?.turnCount, 2)
        XCTAssertEqual(reparsed.first?.estimatedCostUSD ?? -1, 20.0, accuracy: 0.0001)
    }

    func testJSONLRetainsLatest250TurnsAndPreservesFullTotalsAcrossTailAppends() throws {
        let claudeRoot = tempDir.appending(component: "claude-long", directoryHint: .isDirectory)
        let cacheDir = tempDir.appending(component: "cache-long", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: claudeRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        let sessionFile = claudeRoot.appending(component: "long-session.jsonl")
        let initialLines = (1 ... 300).map { index in
            makePricedClaudeTurnLine(index: index, costUSD: 0.01)
        }.joined(separator: "\n") + "\n"
        try Data(initialLines.utf8).write(to: sessionFile)

        let scanner = makeScanner(claudeRoot: claudeRoot, cacheDir: cacheDir)
        let sessions = scanner.scanSync()
        let session = try XCTUnwrap(sessions.first)

        XCTAssertEqual(session.turnCount, 300)
        XCTAssertEqual(session.turns.count, 250)
        XCTAssertEqual(session.turns.first?.turnIndex, 51)
        XCTAssertEqual(session.turns.last?.turnIndex, 300)
        XCTAssertEqual(session.omittedTurnCount, 50)
        XCTAssertTrue(session.hasTruncatedTurns)
        XCTAssertEqual(session.inputTokens, 300 * 1000)
        XCTAssertEqual(session.estimatedCostUSD, 3.00, accuracy: 0.0001)

        // Tail-append 10 more turns and verify sliding window advances to Turns 61...310.
        let appendedLines = (301 ... 310).map { index in
            makePricedClaudeTurnLine(index: index, costUSD: 0.01)
        }.joined(separator: "\n") + "\n"
        try appendLine(appendedLines, to: sessionFile)

        let updated = try XCTUnwrap(scanner.scanSync().first)
        XCTAssertEqual(scanner.lastScanStats.tailAppends, 1)
        XCTAssertEqual(updated.turnCount, 310)
        XCTAssertEqual(updated.turns.count, 250)
        XCTAssertEqual(updated.turns.first?.turnIndex, 61)
        XCTAssertEqual(updated.turns.last?.turnIndex, 310)
        XCTAssertEqual(updated.inputTokens, 310 * 1000)
        XCTAssertEqual(updated.estimatedCostUSD, 3.10, accuracy: 0.0001)
    }

    func testT3RetainsLatest250TurnsAndPreservesFullTotals() throws {
        let dbURL = tempDir.appending(component: "t3-long.sqlite")
        try createLongT3Database(at: dbURL, turnCount: 300)

        let reader = T3Reader(dbURL: dbURL, cacheName: nil)
        let resolver = LocalPricingResolver(customRates: [
            "gemini-2.5-pro": TokenPricingRate(inputPerMillionUSD: 10.0, outputPerMillionUSD: 20.0)
        ])
        let utc = TimeZone(identifier: "UTC") ?? .current
        let sessions = reader.indexedSessionsSync(pricingResolver: resolver, timeZone: utc, maxTurnsPerSession: 250)
        let session = try XCTUnwrap(sessions.first)

        XCTAssertEqual(session.turnCount, 300)
        XCTAssertEqual(session.turns.count, 250)
        XCTAssertEqual(session.turns.first?.turnIndex, 51)
        XCTAssertEqual(session.turns.last?.turnIndex, 300)
        XCTAssertEqual(session.omittedTurnCount, 50)
        XCTAssertEqual(session.inputTokens, 300 * 1000)
        XCTAssertEqual(session.outputTokens, 300 * 500)
        // 300 * (1000 * 10 + 500 * 20) / 1_000_000 = 300 * 0.02 = 6.0 USD
        XCTAssertEqual(session.estimatedCostUSD, 6.0, accuracy: 0.0001)
    }
}

private extension SessionIndexPricingAndTurnsTests {
    func makeScanner(claudeRoot: URL, cacheDir: URL) -> SessionIndexScanner {
        let missingT3 = T3Reader(dbURL: tempDir.appending(component: "missing.sqlite"), cacheName: nil)
        let scanner = SessionIndexScanner(
            claudeRoots: [claudeRoot],
            ompRoots: [],
            codexRoots: [],
            t3Reader: missingT3,
            cacheName: "pricing-turns.json",
            cacheDir: cacheDir,
            coldThrottleInterval: 0
        )
        scanner.nowProvider = { Date(timeIntervalSince1970: 1_798_452_000) }
        scanner.timeZoneProvider = { TimeZone(identifier: "UTC") ?? .current }
        return scanner
    }

    func makeUnpricedClaudeTurnLine(timestamp: String, model: String, input: Int, output: Int) -> String {
        "{\"timestamp\":\"\(timestamp)\",\"message\":{\"role\":\"assistant\","
            + "\"model\":\"\(model)\",\"usage\":{\"input_tokens\":\(input),\"output_tokens\":\(output)}}}"
    }

    func makePricedClaudeTurnLine(index: Int, costUSD: Double) -> String {
        let minute = (index - 1) / 60
        let second = (index - 1) % 60
        let stamp = String(format: "2026-12-28T10:%02d:%02dZ", minute, second)
        return "{\"timestamp\":\"\(stamp)\",\"message\":{\"role\":\"assistant\","
            + "\"model\":\"claude-sonnet-4-5\",\"usage\":{\"input_tokens\":1000,\"output_tokens\":200}},"
            + "\"costUSD\":\(costUSD)}"
    }

    func appendLine(_ line: String, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(line.utf8))
        try handle.close()
    }

    func createLongT3Database(at url: URL, turnCount: Int) throws {
        var database: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path(percentEncoded: false), &database), SQLITE_OK)
        defer { sqlite3_close(database) }

        var statements = [
            """
            CREATE TABLE orchestration_v2_projection_provider_sessions (
                provider_session_id TEXT PRIMARY KEY,
                provider TEXT,
                updated_at TEXT,
                payload_json TEXT
            );
            CREATE TABLE orchestration_v2_projection_provider_threads (
                provider_thread_id TEXT PRIMARY KEY,
                provider_session_id TEXT,
                provider TEXT
            );
            CREATE TABLE orchestration_v2_projection_provider_turns (
                turn_id TEXT PRIMARY KEY,
                provider_thread_id TEXT,
                started_at TEXT,
                completed_at TEXT,
                payload_json TEXT
            );
            INSERT INTO orchestration_v2_projection_provider_sessions VALUES (
                'sess-long', 'antigravity', '2026-12-28T15:00:00Z', '{"model":"gemini-2.5-pro"}'
            );
            INSERT INTO orchestration_v2_projection_provider_threads VALUES (
                'thread-long', 'sess-long', 'antigravity'
            );
            """
        ]
        for index in 1 ... turnCount {
            let minute = (index - 1) / 60
            let second = (index - 1) % 60
            let stamp = String(format: "2026-12-28T12:%02d:%02dZ", minute, second)
            statements.append(
                "INSERT INTO orchestration_v2_projection_provider_turns VALUES ("
                    + "'t\(index)', 'thread-long', '\(stamp)', '\(stamp)', "
                    + "'{\"turnTokenUsage\":{\"inputTokens\":1000,\"outputTokens\":500}}');"
            )
        }
        let sql = statements.joined(separator: "\n")
        XCTAssertEqual(sqlite3_exec(database, sql, nil, nil, nil), SQLITE_OK)
    }
}
