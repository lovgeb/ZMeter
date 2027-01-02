import Foundation
import SQLite3
import XCTest
@testable import ZMeterCore
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

private final class BenchmarkCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = 0

    var value: Int { lock.withLock { storage } }

    func increment() {
        lock.withLock { storage += 1 }
    }

    func reset() {
        lock.withLock { storage = 0 }
    }
}

final class LocalCredentialProbeBenchmarkTests: XCTestCase {
    override func setUp() {
        super.setUp()
        CursorLocalTokenReader.invalidateCache()
        CursorLocalTokenReader.onDatabaseOpen = nil
        ProviderCredentialRegistry.invalidateGitHubCLITokenCache()
    }

    override func tearDown() {
        CursorLocalTokenReader.onDatabaseOpen = nil
        CursorLocalTokenReader.invalidateCache()
        ProviderCredentialRegistry.invalidateGitHubCLITokenCache()
        super.tearDown()
    }

    func testBenchmarkCursorSQLiteProbesAcrossTenConsecutivePollCycles() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let cursorDB = dir.appending(component: "state.vscdb")
        try writeCursorStateDB(at: cursorDB, accessTokenValue: makeTestJWT(subject: "auth0|bench_cursor"))

        let openCounter = BenchmarkCounter()
        CursorLocalTokenReader.onDatabaseOpen = { _ in openCounter.increment() }

        let uncachedElapsedMs = await runCursorPollCycles(count: 10, cursorDB: cursorDB, invalidateEachCycle: true)
        XCTAssertEqual(openCounter.value, 10)

        CursorLocalTokenReader.invalidateCache()
        openCounter.reset()
        _ = await runCursorPollCycles(count: 1, cursorDB: cursorDB, invalidateEachCycle: false)
        let coldOpenCount = openCounter.value
        XCTAssertEqual(coldOpenCount, 1)

        let steadyPollElapsedMs = await runCursorPollCycles(count: 9, cursorDB: cursorDB, invalidateEachCycle: false)
        XCTAssertEqual(openCounter.value - coldOpenCount, 0)

        let directReadStart = CFAbsoluteTimeGetCurrent()
        for _ in 0 ..< 10 {
            _ = CursorLocalTokenReader.readAccessTokenResult(at: cursorDB)
        }
        let avgDirectHitMs = ((CFAbsoluteTimeGetCurrent() - directReadStart) * 1000) / 10.0
        XCTAssertLessThan(avgDirectHitMs, 5.0)
        XCTAssertGreaterThanOrEqual(uncachedElapsedMs, 0)
        XCTAssertGreaterThanOrEqual(steadyPollElapsedMs, 0)
    }

    func testBenchmarkGitHubCLISubprocessProbesAcrossTenConsecutivePollCycles() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let spawnLogURL = dir.appending(component: "gh-spawns.log")
        let fakeGHPath = try makeFakeGHScript(in: dir, spawnLogURL: spawnLogURL)
        let candidatePaths = [fakeGHPath]
        let missingConfig = dir.appending(component: "missing.json")

        let uncachedElapsedMs = await runGitHubCLIPollCycles(
            count: 10,
            candidatePaths: candidatePaths,
            missingConfig: missingConfig,
            invalidateEachCycle: true
        )
        XCTAssertEqual(countLines(at: spawnLogURL), 10)

        try? FileManager.default.removeItem(at: spawnLogURL)
        ProviderCredentialRegistry.invalidateGitHubCLITokenCache()
        _ = await runGitHubCLIPollCycles(
            count: 1,
            candidatePaths: candidatePaths,
            missingConfig: missingConfig,
            invalidateEachCycle: false
        )
        let coldSpawnCount = countLines(at: spawnLogURL)
        XCTAssertEqual(coldSpawnCount, 1)

        let steadyElapsedMs = await runGitHubCLIPollCycles(
            count: 9,
            candidatePaths: candidatePaths,
            missingConfig: missingConfig,
            invalidateEachCycle: false
        )
        XCTAssertEqual(countLines(at: spawnLogURL) - coldSpawnCount, 0)
        XCTAssertLessThan(steadyElapsedMs, uncachedElapsedMs)

        let directHitStart = CFAbsoluteTimeGetCurrent()
        for _ in 0 ..< 10 {
            XCTAssertEqual(
                ProviderCredentialRegistry.readGitHubCLIToken(candidatePaths: candidatePaths),
                "gho_bench_subprocess_token_987654"
            )
        }
        let avgDirectHitMs = ((CFAbsoluteTimeGetCurrent() - directHitStart) * 1000) / 10.0
        XCTAssertLessThan(avgDirectHitMs, 1.0)
    }

    // MARK: - Benchmark Helpers

    private func runCursorPollCycles(
        count: Int,
        cursorDB: URL,
        invalidateEachCycle: Bool
    ) async -> Double {
        let keychain = DirectAPIMockKeychain()
        let cursorBody = Data(
            """
            {"membershipType":"pro","individualUsage":{"plan":{"enabled":true,"used":20,"limit":100,"remaining":80}}}
            """.utf8
        )
        let runner: DirectAPIHTTPTransport.AsyncResponseRunner = { _ in
            DirectAPIHTTPResponse(statusCode: 200, body: cursorBody)
        }
        let start = CFAbsoluteTimeGetCurrent()
        for _ in 0 ..< count {
            if invalidateEachCycle {
                CursorLocalTokenReader.invalidateCache()
            }
            let results = await WebSessionQuotaPoller.pollAllAsync(
                keychain: keychain,
                runner: runner,
                cursorStateDBURL: cursorDB
            )
            XCTAssertEqual(results.first?.provider, "cursor")
        }
        return (CFAbsoluteTimeGetCurrent() - start) * 1000
    }

    private func runGitHubCLIPollCycles(
        count: Int,
        candidatePaths: [String],
        missingConfig: URL,
        invalidateEachCycle: Bool
    ) async -> Double {
        let keychain = DirectAPIMockKeychain()
        let copilotBody = Data(
            #"{"copilot_plan":"pro","quota_snapshots":{"premium_interactions":{"percent_remaining":85}}}"#.utf8
        )
        let runner: DirectAPIHTTPTransport.AsyncResponseRunner = { _ in
            DirectAPIHTTPResponse(statusCode: 200, body: copilotBody)
        }
        let start = CFAbsoluteTimeGetCurrent()
        for _ in 0 ..< count {
            if invalidateEachCycle {
                ProviderCredentialRegistry.invalidateGitHubCLITokenCache()
            }
            let results = await DirectAPIBalancePoller.pollAllAsync(
                keychain: keychain,
                environment: [:],
                localConfigURL: missingConfig,
                runner: runner,
                ghAuthTokenProvider: {
                    ProviderCredentialRegistry.readGitHubCLIToken(candidatePaths: candidatePaths)
                }
            )
            XCTAssertEqual(results.first?.provider, "copilot")
        }
        return (CFAbsoluteTimeGetCurrent() - start) * 1000
    }

    private func makeFakeGHScript(in dir: URL, spawnLogURL: URL) throws -> String {
        let fakeGHURL = dir.appending(component: "gh")
        let fakeGHPath = fakeGHURL.path(percentEncoded: false)
        let script = """
        #!/bin/sh
        echo 1 >> "\(spawnLogURL.path(percentEncoded: false))"
        echo "gho_bench_subprocess_token_987654"
        """
        try Data(script.utf8).write(to: fakeGHURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeGHPath)
        return fakeGHPath
    }

    private func countLines(at url: URL) -> Int {
        guard let data = try? Data(contentsOf: url),
              let content = String(bytes: data, encoding: .utf8) else { return 0 }
        return content.split(separator: "\n").count
    }

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "ZMeterBenchTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeTestJWT(subject: String) -> String {
        let header = Data(#"{"alg":"HS256","typ":"JWT"}"#.utf8)
        let payload = (try? JSONSerialization.data(withJSONObject: ["sub": subject])) ?? Data()
        return "\(base64URL(header)).\(base64URL(payload)).signature"
    }

    private func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private func writeCursorStateDB(at url: URL, accessTokenValue: String) throws {
        var database: OpaquePointer?
        let path = url.path(percentEncoded: false)
        XCTAssertEqual(sqlite3_open(path, &database), SQLITE_OK)
        defer { sqlite3_close(database) }
        let createSQL = "CREATE TABLE IF NOT EXISTS ItemTable (key TEXT PRIMARY KEY, value TEXT);"
        XCTAssertEqual(sqlite3_exec(database, createSQL, nil, nil, nil), SQLITE_OK)
        var stmt: OpaquePointer?
        let insertSQL = "INSERT OR REPLACE INTO ItemTable (key, value) VALUES (?, ?);"
        XCTAssertEqual(sqlite3_prepare_v2(database, insertSQL, -1, &stmt, nil), SQLITE_OK)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, CursorLocalTokenReader.accessTokenItemKey, -1, ReadOnlySQLite.transient)
        sqlite3_bind_text(stmt, 2, accessTokenValue, -1, ReadOnlySQLite.transient)
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
    }
}
