import Foundation
import SQLite3
import XCTest
@testable import ZMeterCore
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

private final class ProbeTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ initial: Date) {
        current = initial
    }

    func now() -> Date { lock.withLock { current } }
    func advance(by interval: TimeInterval) { lock.withLock { current = current.addingTimeInterval(interval) } }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = 0

    var value: Int { lock.withLock { storage } }

    func increment() {
        lock.withLock { storage += 1 }
    }
}

final class LocalCredentialProbeCacheTests: XCTestCase {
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

    func testCursorCacheHitsUnchangedDBAndInvalidatesOnDBAndWALWrites() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appending(component: "state.vscdb")
        let jwt1 = makeTestJWT(subject: "auth0|user_cache_1")
        let jwt2 = makeTestJWT(subject: "auth0|user_cache_2_longer_subject")
        try writeCursorStateDB(at: dbURL, accessTokenValue: jwt1, enableWAL: true)

        let openCounter = LockedCounter()
        CursorLocalTokenReader.onDatabaseOpen = { _ in openCounter.increment() }

        for _ in 0 ..< 5 {
            XCTAssertEqual(CursorLocalTokenReader.readAccessTokenResult(at: dbURL), .token(jwt1))
        }
        XCTAssertEqual(openCounter.value, 1)
        XCTAssertFalse(ZMeterLogger.redact("leak \(jwt1)").contains(jwt1))

        try updateCursorStateDBTokenInWAL(at: dbURL, accessTokenValue: jwt2)
        XCTAssertEqual(CursorLocalTokenReader.readAccessTokenResult(at: dbURL), .token(jwt2))
        XCTAssertEqual(openCounter.value, 2)

        XCTAssertEqual(CursorLocalTokenReader.readAccessTokenResult(at: dbURL), .token(jwt2))
        XCTAssertEqual(openCounter.value, 2)
        XCTAssertFalse(ZMeterLogger.redact("leak \(jwt2)").contains(jwt2))
    }

    func testCursorCacheHandlesEncryptedAndUnreadableOutcomes() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let openCounter = LockedCounter()
        CursorLocalTokenReader.onDatabaseOpen = { _ in openCounter.increment() }

        let encryptedDB = dir.appending(component: "encrypted.vscdb")
        try writeCursorStateDB(at: encryptedDB, accessTokenValue: "cursor-safe-storage:v1:cipher")
        XCTAssertEqual(CursorLocalTokenReader.readAccessTokenResult(at: encryptedDB), .encrypted)
        XCTAssertEqual(CursorLocalTokenReader.readAccessTokenResult(at: encryptedDB), .encrypted)
        XCTAssertEqual(openCounter.value, 1)

        let corruptDB = dir.appending(component: "corrupt.vscdb")
        try Data("not-a-sqlite-db".utf8).write(to: corruptDB)
        XCTAssertEqual(CursorLocalTokenReader.readAccessTokenResult(at: corruptDB), .unreadable)
        XCTAssertEqual(CursorLocalTokenReader.readAccessTokenResult(at: corruptDB), .unreadable)
        XCTAssertEqual(openCounter.value, 2)
    }

    func testCursorCacheMissingNegativeWindowAndImmediateRecoveryOnCreate() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let missingDB = dir.appending(component: "missing.vscdb")
        let baseDate = Date(timeIntervalSince1970: 1_760_000_000)
        let missingOpenCount = LockedCounter()
        let opener: (String, ZMeterLogger) throws -> String? = { _, _ in
            missingOpenCount.increment()
            throw ReadOnlySQLite.SQLiteError.notFound
        }

        XCTAssertEqual(
            CursorLocalTokenReader.readAccessTokenResult(
                at: missingDB, now: baseDate, missingCacheTTL: 30, openDatabase: opener
            ),
            .missing
        )
        XCTAssertEqual(
            CursorLocalTokenReader.readAccessTokenResult(
                at: missingDB, now: baseDate.addingTimeInterval(15), missingCacheTTL: 30, openDatabase: opener
            ),
            .missing
        )
        XCTAssertEqual(missingOpenCount.value, 1)

        XCTAssertEqual(
            CursorLocalTokenReader.readAccessTokenResult(
                at: missingDB, now: baseDate.addingTimeInterval(31), missingCacheTTL: 30, openDatabase: opener
            ),
            .missing
        )
        XCTAssertEqual(missingOpenCount.value, 2)

        let jwt = makeTestJWT(subject: "auth0|user_created")
        try writeCursorStateDB(at: missingDB, accessTokenValue: jwt)
        XCTAssertEqual(
            CursorLocalTokenReader.readAccessTokenResult(
                at: missingDB, now: baseDate.addingTimeInterval(32), missingCacheTTL: 30
            ),
            .token(jwt)
        )
    }

    func testGitHubCLITokenCachePositiveAndNegativeTTLs() {
        let clock = ProbeTestClock(Date(timeIntervalSince1970: 1_760_000_000))
        let config = ProviderCredentialRegistry.GHCLITokenCacheConfig(
            positiveTTL: 300,
            negativeTTL: 120,
            now: { clock.now() }
        )
        let paths = ["/test/bin/gh-ttl"]
        let probeCalls = LockedCounter()

        let first = ProviderCredentialRegistry.readGitHubCLITokenCached(candidatePaths: paths, config: config) { _ in
            probeCalls.increment()
            return "gho_cached_token_v1"
        }
        XCTAssertEqual(first, "gho_cached_token_v1")
        XCTAssertEqual(probeCalls.value, 1)
        XCTAssertFalse(ZMeterLogger.redact("secret gho_cached_token_v1").contains("gho_cached_token_v1"))

        clock.advance(by: 100)
        let second = ProviderCredentialRegistry.readGitHubCLITokenCached(candidatePaths: paths, config: config) { _ in
            probeCalls.increment()
            return "gho_should_not_be_called"
        }
        XCTAssertEqual(second, "gho_cached_token_v1")
        XCTAssertEqual(probeCalls.value, 1)

        clock.advance(by: 205)
        let miss = ProviderCredentialRegistry.readGitHubCLITokenCached(candidatePaths: paths, config: config) { _ in
            probeCalls.increment()
            return nil
        }
        XCTAssertNil(miss)
        XCTAssertEqual(probeCalls.value, 2)

        clock.advance(by: 60)
        XCTAssertNil(ProviderCredentialRegistry.readGitHubCLITokenCached(candidatePaths: paths, config: config) { _ in
            probeCalls.increment()
            return "gho_should_not_be_called"
        })
        XCTAssertEqual(probeCalls.value, 2)

        clock.advance(by: 65)
        let recovered = ProviderCredentialRegistry.readGitHubCLITokenCached(
            candidatePaths: paths, config: config
        ) { _ in
            probeCalls.increment()
            return "gho_recovered_token_v2"
        }
        XCTAssertEqual(recovered, "gho_recovered_token_v2")
        XCTAssertEqual(probeCalls.value, 3)
    }

    func testGitHubCLITokenCacheDeduplicatesConcurrentInFlightProbes() {
        let paths = ["/test/bin/gh-concurrent"]
        let probeStarted = DispatchSemaphore(value: 0)
        let releaseProbe = DispatchSemaphore(value: 0)
        let probeCalls = LockedCounter()
        let results = LockedList<String>()
        let group = DispatchGroup()
        let queue = DispatchQueue(label: "zmeter.test.gh.concurrent", attributes: .concurrent)

        for _ in 0 ..< 6 {
            group.enter()
            queue.async {
                let token = ProviderCredentialRegistry.readGitHubCLITokenCached(candidatePaths: paths) { _ in
                    probeCalls.increment()
                    probeStarted.signal()
                    _ = releaseProbe.wait(timeout: .now() + 2)
                    return "gho_shared_inflight_token"
                }
                if let token {
                    results.append(token)
                }
                group.leave()
            }
        }

        XCTAssertEqual(probeStarted.wait(timeout: .now() + 2), .success)
        Thread.sleep(forTimeInterval: 0.05)
        releaseProbe.signal()
        XCTAssertEqual(group.wait(timeout: .now() + 3), .success)

        XCTAssertEqual(probeCalls.value, 1)
        XCTAssertEqual(results.snapshot().count, 6)
        XCTAssertTrue(results.snapshot().allSatisfy { $0 == "gho_shared_inflight_token" })
    }

    // MARK: - Helpers

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "ZMeterLocalCacheTests-\(UUID().uuidString)", directoryHint: .isDirectory)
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

    private func writeCursorStateDB(at url: URL, accessTokenValue: String, enableWAL: Bool = false) throws {
        var database: OpaquePointer?
        let path = url.path(percentEncoded: false)
        XCTAssertEqual(sqlite3_open(path, &database), SQLITE_OK)
        defer { sqlite3_close(database) }
        if enableWAL {
            XCTAssertEqual(sqlite3_exec(database, "PRAGMA journal_mode=WAL;", nil, nil, nil), SQLITE_OK)
        }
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

    private func updateCursorStateDBTokenInWAL(at url: URL, accessTokenValue: String) throws {
        var database: OpaquePointer?
        let path = url.path(percentEncoded: false)
        XCTAssertEqual(sqlite3_open(path, &database), SQLITE_OK)
        defer { sqlite3_close(database) }
        XCTAssertEqual(sqlite3_exec(database, "PRAGMA wal_autocheckpoint=0;", nil, nil, nil), SQLITE_OK)
        var stmt: OpaquePointer?
        let insertSQL = "INSERT OR REPLACE INTO ItemTable (key, value) VALUES (?, ?);"
        XCTAssertEqual(sqlite3_prepare_v2(database, insertSQL, -1, &stmt, nil), SQLITE_OK)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, CursorLocalTokenReader.accessTokenItemKey, -1, ReadOnlySQLite.transient)
        sqlite3_bind_text(stmt, 2, accessTokenValue, -1, ReadOnlySQLite.transient)
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
    }
}
