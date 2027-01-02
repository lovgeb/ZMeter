import Foundation
import SQLite3
import XCTest
@testable import ZMeterCore
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

private final class OffloadTestCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = 0

    var value: Int { lock.withLock { storage } }

    func increment() {
        lock.withLock { storage += 1 }
    }
}

final class AsyncQuotaPollOffloadTests: XCTestCase {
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

    func testCopilot401And403InvalidateGitHubCLITokenCache() async throws {
        let paths = ["/test/bin/gh-auth-invalidation"]
        let probeCalls = OffloadTestCounter()

        let token1 = ProviderCredentialRegistry.readGitHubCLITokenCached(candidatePaths: paths) { _ in
            probeCalls.increment()
            return "gho_stale_token_1"
        }
        XCTAssertEqual(token1, "gho_stale_token_1")
        XCTAssertEqual(probeCalls.value, 1)

        do {
            _ = try await DirectAPIBalancePoller.fetchBalanceAsync(
                for: "copilot",
                apiKey: "gho_stale_token_1",
                runner: { _ in DirectAPIHTTPResponse(statusCode: 401, body: Data()) }
            )
            XCTFail("Expected 401 authentication error")
        } catch let error as DirectAPIBalanceError {
            XCTAssertEqual(error, .authenticationFailed(statusCode: 401))
        }

        let token2 = ProviderCredentialRegistry.readGitHubCLITokenCached(candidatePaths: paths) { _ in
            probeCalls.increment()
            return "gho_refreshed_token_2"
        }
        XCTAssertEqual(token2, "gho_refreshed_token_2")
        XCTAssertEqual(probeCalls.value, 2)

        XCTAssertThrowsError(try DirectAPIBalancePoller.fetchBalance(
            for: "copilot",
            apiKey: "gho_refreshed_token_2",
            runner: { _ in DirectAPIHTTPResponse(statusCode: 403, body: Data()) }
        ))

        let token3 = ProviderCredentialRegistry.readGitHubCLITokenCached(candidatePaths: paths) { _ in
            probeCalls.increment()
            return "gho_refreshed_token_3"
        }
        XCTAssertEqual(token3, "gho_refreshed_token_3")
        XCTAssertEqual(probeCalls.value, 3)
    }

    func testTokscaleServiceManualRefreshAndCredentialClearInvalidateBothCaches() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let cursorDB = dir.appending(component: "state.vscdb")
        try writeCursorStateDB(at: cursorDB, accessTokenValue: makeTestJWT(subject: "auth0|user_invalidate"))

        let cursorOpens = OffloadTestCounter()
        CursorLocalTokenReader.onDatabaseOpen = { _ in cursorOpens.increment() }
        let ghProbes = OffloadTestCounter()
        let ghPaths = ["/test/bin/gh-tokscale-invalidation"]

        let suiteName = "ZMeterTests.LocalCacheInvalidation.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let service = TokscaleService(
            keychain: DirectAPIMockKeychain(),
            localConfigURL: dir.appending(component: "missing.json"),
            cursorStateDBURL: cursorDB,
            userDefaults: defaults,
            environmentProvider: { [:] },
            shellWhichProvider: { _ in nil },
            isExecutableFile: { _ in false },
            commandRunner: { _, _, _, _ in Data("[]".utf8) }
        )

        _ = CursorLocalTokenReader.readAccessTokenResult(at: cursorDB)
        _ = ProviderCredentialRegistry.readGitHubCLITokenCached(candidatePaths: ghPaths) { _ in
            ghProbes.increment()
            return "gho_before_clear"
        }
        XCTAssertEqual(cursorOpens.value, 1)
        XCTAssertEqual(ghProbes.value, 1)

        _ = service.deleteAPIKeyFromKeychain(forProvider: "copilot")
        _ = CursorLocalTokenReader.readAccessTokenResult(at: cursorDB)
        _ = ProviderCredentialRegistry.readGitHubCLITokenCached(candidatePaths: ghPaths) { _ in
            ghProbes.increment()
            return "gho_after_clear"
        }
        XCTAssertEqual(cursorOpens.value, 2)
        XCTAssertEqual(ghProbes.value, 2)

        let refreshDone = expectation(description: "manual refresh completes")
        service.fetchQuota(ignoreBackoff: true) { _, _ in refreshDone.fulfill() }
        wait(for: [refreshDone], timeout: 3.0)

        _ = CursorLocalTokenReader.readAccessTokenResult(at: cursorDB)
        _ = ProviderCredentialRegistry.readGitHubCLITokenCached(candidatePaths: ghPaths) { _ in
            ghProbes.increment()
            return "gho_after_manual_refresh"
        }
        XCTAssertGreaterThanOrEqual(cursorOpens.value, 3)
        XCTAssertEqual(ghProbes.value, 3)
    }

    func testDirectAPIPollerSkipsBackedOffCopilotProbeAndOffloadsResolution() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let suiteName = "ZMeterTests.DirectOffloadBackoff.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let baseDate = Date(timeIntervalSince1970: 1_760_000_000)
        let backoffStore = QuotaBackoffStore(defaults: defaults)
        backoffStore.recordRateLimit(for: .directAPI(provider: "copilot"), retryAfter: nil, at: baseDate)

        let keychain = DirectAPIMockKeychain()
        keychain.saveKey("sk-openrouter-key", account: KeychainStore.providerAccount(for: "openrouter"))

        let ghProbes = OffloadTestCounter()
        let ghOnQueue = OffloadTestCounter()
        let provider: () -> String? = {
            ghProbes.increment()
            if DispatchQueue.getSpecific(key: QuotaPollingSupport.credentialResolutionQueueKey) == true {
                ghOnQueue.increment()
            }
            return "gho_offloaded_token"
        }
        let copilotBody = Data(#"{"copilot_plan":"pro","quota_snapshots":{"chat":{"percent_remaining":90}}}"#.utf8)
        let openRouterBody = Data(#"{"data":{"total_credits":10,"total_usage":2}}"#.utf8)
        let runner: DirectAPIHTTPTransport.AsyncResponseRunner = { request in
            let body = request.url?.absoluteString.contains("copilot") == true ? copilotBody : openRouterBody
            return DirectAPIHTTPResponse(statusCode: 200, body: body)
        }
        let missingConfig = dir.appending(component: "missing.json")

        let skipped = await DirectAPIBalancePoller.pollAllAsync(
            keychain: keychain, environment: [:], localConfigURL: missingConfig, runner: runner,
            ghAuthTokenProvider: provider, backoffStore: backoffStore, ignoreBackoff: false,
            now: baseDate.addingTimeInterval(10)
        )
        XCTAssertEqual(ghProbes.value, 0)
        if case let .failure(error) = skipped.first(where: { $0.provider == "copilot" })?.result {
            XCTAssertEqual(error as? DirectAPIBalanceError, .rateLimited(retryAfter: 50))
        } else {
            XCTFail("Expected backed-off copilot to emit rateLimited without probing")
        }

        _ = await DirectAPIBalancePoller.pollAllAsync(
            keychain: keychain, environment: [:], localConfigURL: missingConfig, runner: runner,
            ghAuthTokenProvider: provider, backoffStore: backoffStore, ignoreBackoff: true,
            now: baseDate.addingTimeInterval(10)
        )
        XCTAssertEqual(ghProbes.value, 1)
        XCTAssertEqual(ghOnQueue.value, 1)
    }

    func testWebSessionPollerSkipsBackedOffCursorProbeAndOffloadsResolution() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let suiteName = "ZMeterTests.WebOffloadBackoff.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let baseDate = Date(timeIntervalSince1970: 1_760_000_000)
        let backoffStore = QuotaBackoffStore(defaults: defaults)
        backoffStore.recordRateLimit(for: .webSession(provider: "cursor"), retryAfter: nil, at: baseDate)

        let cursorDB = dir.appending(component: "state.vscdb")
        try writeCursorStateDB(at: cursorDB, accessTokenValue: makeTestJWT(subject: "auth0|user_backoff"))

        let cursorOpens = OffloadTestCounter()
        let cursorOnQueue = OffloadTestCounter()
        CursorLocalTokenReader.onDatabaseOpen = { _ in
            cursorOpens.increment()
            if DispatchQueue.getSpecific(key: QuotaPollingSupport.credentialResolutionQueueKey) == true {
                cursorOnQueue.increment()
            }
        }

        let keychain = DirectAPIMockKeychain()
        let skipped = await WebSessionQuotaPoller.pollAllAsync(
            keychain: keychain,
            runner: { _ in DirectAPIHTTPResponse(statusCode: 200, body: Data()) },
            cursorStateDBURL: cursorDB,
            backoffStore: backoffStore,
            ignoreBackoff: false,
            now: baseDate.addingTimeInterval(15)
        )
        XCTAssertEqual(cursorOpens.value, 0)
        if case let .failure(error) = skipped.first(where: { $0.provider == "cursor" })?.result {
            XCTAssertEqual(error as? DirectAPIBalanceError, .rateLimited(retryAfter: 45))
        } else {
            XCTFail("Expected backed-off cursor to emit rateLimited without opening SQLite")
        }

        let cursorBody = Data(
            """
            {"membershipType":"pro","individualUsage":{"plan":{"enabled":true,"used":10,"limit":100,"remaining":90}}}
            """.utf8
        )
        _ = await WebSessionQuotaPoller.pollAllAsync(
            keychain: keychain,
            runner: { _ in DirectAPIHTTPResponse(statusCode: 200, body: cursorBody) },
            cursorStateDBURL: cursorDB,
            backoffStore: backoffStore,
            ignoreBackoff: true,
            now: baseDate.addingTimeInterval(15)
        )
        XCTAssertEqual(cursorOpens.value, 1)
        XCTAssertEqual(cursorOnQueue.value, 1)
    }

    // MARK: - Helpers

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "ZMeterOffloadTests-\(UUID().uuidString)", directoryHint: .isDirectory)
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
