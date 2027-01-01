import Foundation
import SQLite3
import XCTest
@testable import ZMeterCore

final class SessionIndexScannerTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-session-index-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testScansClaudeOmpCodexWithZeroPIIAndModelSwitches() throws {
        let roots = try makeFixtureRoots()
        try writeMultiAgentFixtures(to: roots)

        let missingT3 = T3Reader(dbURL: tempDir.appending(component: "missing.sqlite"), cacheName: nil)
        let scanner = SessionIndexScanner(
            claudeRoots: [roots.claude],
            ompRoots: [roots.omp],
            codexRoots: [roots.codex],
            t3Reader: missingT3,
            cacheName: "test-sessions.json",
            cacheDir: roots.cache
        )
        scanner.timeZoneProvider = { TimeZone(identifier: "UTC") ?? .current }

        let sessions = scanner.scanSync()
        XCTAssertEqual(sessions.count, 3)

        let claude = try XCTUnwrap(sessions.first { $0.agentID == "claude" })
        XCTAssertEqual(claude.dayKey, "2026-12-28")
        XCTAssertEqual(claude.turnCount, 2)
        XCTAssertEqual(claude.modelSwitches.count, 1)
        XCTAssertEqual(claude.modelSwitches[0].fromModel, "claude-sonnet-4-5")
        XCTAssertEqual(claude.modelSwitches[0].toModel, "claude-opus-4-1")
        XCTAssertEqual(claude.primaryModel, "claude-opus-4-1")
        XCTAssertEqual(claude.estimatedCostUSD, 2.27, accuracy: 0.0001)
        XCTAssertFalse(claude.searchableText.contains("secret_prompt"))

        let omp = try XCTUnwrap(sessions.first { $0.agentID == OmpReader.clientID })
        XCTAssertEqual(omp.turnCount, 1)
        XCTAssertEqual(omp.primaryModel, "claude-haiku-4-5")
        XCTAssertEqual(omp.estimatedCostUSD, 0.14, accuracy: 0.0001)

        let codex = try XCTUnwrap(sessions.first { $0.agentID == "codex" })
        XCTAssertEqual(codex.turnCount, 1)
        XCTAssertEqual(codex.primaryModel, "gpt-5-codex")
        XCTAssertEqual(codex.totalTokens, 40000)

        let encoded = try JSONEncoder().encode(sessions)
        let rawJSON = try XCTUnwrap(String(bytes: encoded, encoding: .utf8))
        XCTAssertFalse(rawJSON.contains("SECRET_PROMPT"))
        XCTAssertFalse(rawJSON.contains("SECRET_REPLY"))
    }

    func testPartitionedCacheSkipsUnchangedFilesAndHandlesTailAppends() throws {
        let claudeRoot = tempDir.appending(component: "claude", directoryHint: .isDirectory)
        let cacheDir = tempDir.appending(component: "cache", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: claudeRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        let sessionFile = claudeRoot.appending(component: "incremental.jsonl")
        let firstLine = makeClaudeTurnLine(ClaudeTurnFixture(
            timestamp: "2026-12-28T10:00:00Z",
            model: "claude-sonnet-4-5",
            input: 1000,
            output: 500,
            cacheRead: 4000,
            costUSD: 0.10
        ))
        try Data((firstLine + "\n").utf8).write(to: sessionFile)

        let fixedNow = Date(timeIntervalSince1970: 1_798_452_000)
        let scanner1 = makeSingleRootScanner(claudeRoot: claudeRoot, cacheDir: cacheDir, now: fixedNow)
        XCTAssertEqual(scanner1.scanSync().count, 1)
        XCTAssertEqual(scanner1.lastScanStats.filesParsed, 1)
        XCTAssertEqual(scanner1.lastScanStats.cacheHits, 0)

        let hotURL = ReaderDiskCache.hotURL(for: "inc-sessions.json", in: cacheDir)
        let coldURL = ReaderDiskCache.coldURL(for: "inc-sessions.json", in: cacheDir)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: hotURL.path(percentEncoded: false))
                || FileManager.default.fileExists(atPath: coldURL.path(percentEncoded: false))
        )

        let scanner2 = makeSingleRootScanner(claudeRoot: claudeRoot, cacheDir: cacheDir, now: fixedNow)
        XCTAssertEqual(scanner2.scanSync().count, 1)
        XCTAssertEqual(scanner2.lastScanStats.filesParsed, 0)
        XCTAssertEqual(scanner2.lastScanStats.cacheHits, 1)

        let secondLine = makeClaudeTurnLine(ClaudeTurnFixture(
            timestamp: "2026-12-28T10:05:00Z",
            model: "claude-sonnet-4-5",
            input: 2000,
            output: 800,
            cacheRead: 6000,
            costUSD: 0.22
        ))
        try appendLine(secondLine + "\n", to: sessionFile)

        let appended = scanner2.scanSync()
        XCTAssertEqual(appended.count, 1)
        XCTAssertEqual(scanner2.lastScanStats.tailAppends, 1)
        XCTAssertEqual(scanner2.lastScanStats.filesParsed, 0)
        XCTAssertEqual(appended[0].turnCount, 2)
        XCTAssertEqual(appended[0].estimatedCostUSD, 0.32, accuracy: 0.0001)
    }

    func testT3ReaderExtractsSessionsAndTurnsFromSQLite() throws {
        let dbURL = tempDir.appending(component: "t3-state.sqlite")
        try createSampleT3Database(at: dbURL)

        let reader = T3Reader(dbURL: dbURL, cacheName: nil)
        let utc = TimeZone(identifier: "UTC") ?? .current
        let sessions = reader.indexedSessionsSync(timeZone: utc)
        XCTAssertEqual(sessions.count, 1)

        let session = try XCTUnwrap(sessions.first)
        XCTAssertEqual(session.agentID, "antigravity")
        XCTAssertEqual(session.dayKey, "2026-12-28")
        XCTAssertEqual(session.primaryModel, "gemini-2.5-pro")
        XCTAssertEqual(session.turnCount, 2)
        XCTAssertEqual(session.turns.count, 2)
        XCTAssertEqual(session.inputTokens, 15000)
        XCTAssertEqual(session.outputTokens, 4500)
        XCTAssertEqual(session.cacheReadTokens, 30000)
    }

    func testT3CacheInvalidatesWhenCustomPricingRateValueChanges() throws {
        let dbURL = tempDir.appending(component: "t3-pricing-state.sqlite")
        try createSampleT3Database(at: dbURL)

        let reader = T3Reader(dbURL: dbURL, cacheName: nil)
        let scanner = SessionIndexScanner(
            claudeRoots: [],
            ompRoots: [],
            codexRoots: [],
            t3Reader: reader,
            cacheName: nil
        )
        scanner.timeZoneProvider = { TimeZone(identifier: "UTC") ?? .current }

        let resolverV1 = LocalPricingResolver(customRates: [
            "gemini-2.5-pro": TokenPricingRate(
                inputPerMillionUSD: 10.0,
                outputPerMillionUSD: 20.0,
                cacheReadPerMillionUSD: 1.0
            )
        ])
        let first = scanner.scanSync(pricingResolver: resolverV1)
        XCTAssertEqual(scanner.lastScanStats.sqliteOpened, 1)
        XCTAssertEqual(scanner.lastScanStats.cacheHits, 0)

        let cached = scanner.scanSync(pricingResolver: resolverV1)
        XCTAssertEqual(scanner.lastScanStats.sqliteOpened, 0)
        XCTAssertEqual(scanner.lastScanStats.cacheHits, 1)
        XCTAssertEqual(cached.first?.estimatedCostUSD ?? 0, first.first?.estimatedCostUSD ?? -1, accuracy: 0.0001)

        let resolverV2 = LocalPricingResolver(customRates: [
            "gemini-2.5-pro": TokenPricingRate(
                inputPerMillionUSD: 20.0,
                outputPerMillionUSD: 40.0,
                cacheReadPerMillionUSD: 2.0
            )
        ])
        let updated = scanner.scanSync(pricingResolver: resolverV2)
        XCTAssertEqual(scanner.lastScanStats.sqliteOpened, 1)
        XCTAssertEqual(scanner.lastScanStats.cacheHits, 0)
        XCTAssertGreaterThan(updated.first?.estimatedCostUSD ?? 0, first.first?.estimatedCostUSD ?? 0)
    }

    func testCodexCamelCaseTokensAndNestedCost() throws {
        let roots = try makeFixtureRoots()
        let codexLines = [
            "{\"timestamp\":\"2026-12-28T17:00:00Z\",\"type\":\"turn_context\","
                + "\"payload\":{\"model\":\"gpt-5.4-codex\"}}",
            "{\"timestamp\":\"2026-12-28T17:00:30Z\",\"type\":\"event_msg\","
                + "\"payload\":{\"usage\":{\"inputTokens\":1500,\"outputTokens\":400,"
                + "\"cacheReadInputTokens\":6000,\"cacheCreationInputTokens\":900,"
                + "\"reasoningTokens\":350,\"cost\":{\"total\":0.73}}}}"
        ].joined(separator: "\n") + "\n"
        try Data(codexLines.utf8).write(to: roots.codex.appending(component: "codex-camel.jsonl"))

        let missingT3 = T3Reader(dbURL: tempDir.appending(component: "missing.sqlite"), cacheName: nil)
        let scanner = SessionIndexScanner(
            claudeRoots: [],
            ompRoots: [],
            codexRoots: [roots.codex],
            t3Reader: missingT3,
            cacheName: nil
        )
        scanner.timeZoneProvider = { TimeZone(identifier: "UTC") ?? .current }

        let sessions = scanner.scanSync()
        let codex = try XCTUnwrap(sessions.first { $0.agentID == "codex" })
        XCTAssertEqual(codex.primaryModel, "gpt-5.4-codex")
        XCTAssertEqual(codex.inputTokens, 1500)
        XCTAssertEqual(codex.outputTokens, 400)
        XCTAssertEqual(codex.cacheReadTokens, 6000)
        XCTAssertEqual(codex.cacheWriteTokens, 900)
        XCTAssertEqual(codex.reasoningTokens, 350)
        XCTAssertEqual(codex.totalTokens, 9150)
        XCTAssertEqual(codex.estimatedCostUSD, 0.73, accuracy: 0.0001)
        XCTAssertEqual(codex.turns.first?.isExplicitCost, true)
    }
}

private extension SessionIndexScannerTests {
    struct FixtureRoots {
        let claude: URL
        let omp: URL
        let codex: URL
        let cache: URL
    }

    func makeFixtureRoots() throws -> FixtureRoots {
        let roots = FixtureRoots(
            claude: tempDir.appending(component: "claude", directoryHint: .isDirectory),
            omp: tempDir.appending(component: "omp", directoryHint: .isDirectory),
            codex: tempDir.appending(component: "codex", directoryHint: .isDirectory),
            cache: tempDir.appending(component: "cache", directoryHint: .isDirectory)
        )
        for dir in [roots.claude, roots.omp, roots.codex, roots.cache] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return roots
    }

    func writeMultiAgentFixtures(to roots: FixtureRoots) throws {
        let claudeLines = [
            "{\"timestamp\":\"2026-12-28T14:22:00Z\","
                + "\"message\":{\"role\":\"user\",\"content\":\"SECRET_PROMPT_DO_NOT_STORE\"}}",
            makeClaudeTurnLine(ClaudeTurnFixture(
                timestamp: "2026-12-28T14:22:10Z",
                model: "claude-sonnet-4-5",
                input: 10000,
                output: 2000,
                cacheRead: 30000,
                cacheWrite: 2000,
                costUSD: 0.42,
                content: "SECRET_REPLY"
            )),
            makeClaudeTurnLine(ClaudeTurnFixture(
                timestamp: "2026-12-28T14:25:00Z",
                model: "claude-opus-4-1",
                input: 20000,
                output: 4000,
                cacheRead: 80000,
                costUSD: 1.85
            ))
        ].joined(separator: "\n") + "\n"
        try Data(claudeLines.utf8).write(to: roots.claude.appending(component: "session-alpha.jsonl"))

        let ompLines = [
            "{\"timestamp\":\"2026-12-28T11:05:00Z\","
                + "\"message\":{\"model\":\"brave\",\"usage\":{\"input\":0,\"output\":0}}}",
            "{\"timestamp\":\"2026-12-28T11:05:15Z\","
                + "\"message\":{\"model\":\"claude-haiku-4-5\","
                + "\"usage\":{\"input\":5000,\"output\":1500,\"cacheRead\":20000,"
                + "\"cacheWrite\":500,\"cost\":{\"total\":0.14}}}}"
        ].joined(separator: "\n") + "\n"
        try Data(ompLines.utf8).write(to: roots.omp.appending(component: "omp-run.jsonl"))

        let codexLines = [
            "{\"timestamp\":\"2026-12-28T16:40:00Z\","
                + "\"type\":\"turn_context\",\"payload\":{\"model\":\"gpt-5-codex\"}}",
            "{\"timestamp\":\"2026-12-28T16:40:20Z\",\"type\":\"event_msg\","
                + "\"payload\":{\"info\":{\"last_token_usage\":"
                + "{\"input_tokens\":12000,\"output_tokens\":3000,"
                + "\"cached_input_tokens\":24000,\"reasoning_output_tokens\":1000}}}}"
        ].joined(separator: "\n") + "\n"
        try Data(codexLines.utf8).write(to: roots.codex.appending(component: "codex-run.jsonl"))
    }

    struct ClaudeTurnFixture {
        let timestamp: String
        let model: String
        let input: Int
        let output: Int
        let cacheRead: Int
        var cacheWrite: Int = 0
        let costUSD: Double
        var content: String?
    }

    func makeClaudeTurnLine(_ fixture: ClaudeTurnFixture) -> String {
        let contentField = fixture.content.map { ",\"content\":\"\($0)\"" } ?? ""
        return "{\"timestamp\":\"\(fixture.timestamp)\",\"message\":{\"role\":\"assistant\","
            + "\"model\":\"\(fixture.model)\"\(contentField),\"usage\":{\"input_tokens\":\(fixture.input),"
            + "\"output_tokens\":\(fixture.output),\"cache_read_input_tokens\":\(fixture.cacheRead),"
            + "\"cache_creation_input_tokens\":\(fixture.cacheWrite)}},\"costUSD\":\(fixture.costUSD)}"
    }

    func makeSingleRootScanner(claudeRoot: URL, cacheDir: URL, now: Date) -> SessionIndexScanner {
        let missingT3 = T3Reader(dbURL: tempDir.appending(component: "missing.sqlite"), cacheName: nil)
        let scanner = SessionIndexScanner(
            claudeRoots: [claudeRoot],
            ompRoots: [],
            codexRoots: [],
            t3Reader: missingT3,
            cacheName: "inc-sessions.json",
            cacheDir: cacheDir,
            coldThrottleInterval: 0
        )
        scanner.nowProvider = { now }
        return scanner
    }

    func appendLine(_ line: String, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(line.utf8))
        try handle.close()
    }

    func createSampleT3Database(at url: URL) throws {
        var database: OpaquePointer?
        let status = sqlite3_open(url.path(percentEncoded: false), &database)
        XCTAssertEqual(status, SQLITE_OK)
        defer { sqlite3_close(database) }

        let schema = """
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
            'sess-1', 'antigravity', '2026-12-28T15:00:00Z', '{"model":"gemini-2.5-pro"}'
        );
        INSERT INTO orchestration_v2_projection_provider_threads VALUES (
            'thread-1', 'sess-1', 'antigravity'
        );
        INSERT INTO orchestration_v2_projection_provider_turns VALUES (
            't1', 'thread-1', '2026-12-28T14:50:00Z', '2026-12-28T14:51:00Z',
            '{"turnTokenUsage":{"inputTokens":5000,"outputTokens":1500,"cachedInputTokens":10000}}'
        );
        INSERT INTO orchestration_v2_projection_provider_turns VALUES (
            't2', 'thread-1', '2026-12-28T14:55:00Z', '2026-12-28T14:56:00Z',
            '{"turnTokenUsage":{"inputTokens":10000,"outputTokens":3000,"cachedInputTokens":20000}}'
        );
        """
        let execResult = sqlite3_exec(database, schema, nil, nil, nil)
        XCTAssertEqual(execResult, SQLITE_OK)
    }
}
