import Foundation
import SQLite3
import XCTest
@testable import ZMeterCore
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

final class CursorQuotaPollerTests: XCTestCase {
    func testCursorLocalTokenReaderReadsPlainAndJSONQuotedJWT() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let jwt = makeTestJWT(subject: "auth0|user_cursor_42")
        let plainDB = dir.appending(component: "plain-state.vscdb")
        try writeCursorStateDB(at: plainDB, accessTokenValue: jwt)

        XCTAssertEqual(CursorLocalTokenReader.readAccessTokenResult(at: plainDB), .token(jwt))
        XCTAssertEqual(CursorLocalTokenReader.readAccessToken(at: plainDB), jwt)
        XCTAssertEqual(CursorLocalTokenReader.extractUserID(fromJWT: jwt), "user_cursor_42")
        XCTAssertFalse(ZMeterLogger.redact("leak \(jwt)").contains(jwt))

        let quotedDB = dir.appending(component: "quoted-state.vscdb")
        try writeCursorStateDB(at: quotedDB, accessTokenValue: "\"\(jwt)\"")
        XCTAssertEqual(CursorLocalTokenReader.readAccessTokenResult(at: quotedDB), .token(jwt))

        for maliciousSub in [
            "auth0|user_1; Domain=evil.com",
            "auth0|user_1\r\nX-Injected: 1",
            "auth0|user_1\nSet-Cookie: a=b"
        ] {
            let malformedJWT = makeTestJWT(subject: maliciousSub)
            XCTAssertNil(CursorLocalTokenReader.extractUserID(fromJWT: malformedJWT))
        }
    }

    func testCursorLocalTokenReaderHandlesEncryptedAndMissingGracefully() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let missingDB = dir.appending(component: "does-not-exist.vscdb")
        XCTAssertEqual(CursorLocalTokenReader.readAccessTokenResult(at: missingDB), .missing)
        XCTAssertNil(CursorLocalTokenReader.readAccessToken(at: missingDB))

        let encryptedDB = dir.appending(component: "encrypted-state.vscdb")
        try writeCursorStateDB(at: encryptedDB, accessTokenValue: "cursor-safe-storage:v1:abc123encrypted")
        XCTAssertEqual(CursorLocalTokenReader.readAccessTokenResult(at: encryptedDB), .encrypted)
        XCTAssertNil(CursorLocalTokenReader.readAccessToken(at: encryptedDB))
    }

    func testCursorUsageSummaryParsingMonthlyAndOnDemand() throws {
        let json = """
        {
          "membershipType": "pro",
          "billingCycleEnd": "2026-05-01T00:00:00Z",
          "individualUsage": {
            "plan": {
              "enabled": true,
              "used": 190,
              "limit": 500,
              "remaining": 310
            },
            "onDemand": {
              "enabled": true,
              "used": 420,
              "limit": 2000,
              "remaining": 1580
            }
          }
        }
        """
        let quota = try WebSessionQuotaPoller.parseCursorUsageSummaryResponse(Data(json.utf8))
        XCTAssertEqual(quota.canonicalKey, "cursor")
        XCTAssertEqual(quota.provider, "Cursor")
        XCTAssertEqual(quota.plan, "Pro")
        XCTAssertEqual(quota.metrics.count, 2)
        XCTAssertEqual(quota.metrics[0].label, "Monthly")
        XCTAssertEqual(quota.metrics[0].remainingPercent ?? 0, 62.0, accuracy: 0.01)
        XCTAssertNil(quota.metrics[0].remainingLabel)
        XCTAssertNotNil(quota.metrics[0].resetsAt)
        XCTAssertEqual(quota.metrics[1].label, "On-Demand")
        XCTAssertEqual(quota.metrics[1].remainingLabel, "$4.20 / $20.00")
    }

    func testCursorFetchSendsCookieHeaderFromLocalJWTAndRejectsAuthErrors() throws {
        let jwt = makeTestJWT(subject: "auth0|user_999")
        let capturedRequests = LockedList<URLRequest>()
        let body = """
        {
          "membershipType": "pro",
          "billingCycleEnd": "2026-05-01T00:00:00Z",
          "individualUsage": {
            "plan": { "enabled": true, "used": 100, "limit": 500, "remaining": 400 }
          }
        }
        """
        let quota = try WebSessionQuotaPoller.fetchQuota(
            for: "cursor",
            credential: .localToken(jwt),
            runner: { request in
                capturedRequests.append(request)
                return DirectAPIHTTPResponse(statusCode: 200, body: Data(body.utf8))
            }
        )
        XCTAssertEqual(quota.canonicalKey, "cursor")
        XCTAssertEqual(quota.metrics.first?.remainingPercent ?? 0, 80.0, accuracy: 0.01)

        let request = try XCTUnwrap(capturedRequests.snapshot().first)
        XCTAssertEqual(request.url?.absoluteString, WebSessionQuotaPoller.cursorUsageSummaryURLString)
        XCTAssertEqual(
            request.value(forHTTPHeaderField: "Cookie"),
            "WorkosCursorSessionToken=user_999%3A%3A\(jwt)"
        )
        XCTAssertFalse(request.httpShouldHandleCookies)

        for statusCode in [401, 403] {
            XCTAssertThrowsError(try WebSessionQuotaPoller.fetchQuota(
                for: "cursor",
                credential: .localToken(jwt),
                runner: { _ in DirectAPIHTTPResponse(statusCode: statusCode, body: Data()) }
            )) { error in
                XCTAssertEqual(error as? DirectAPIBalanceError, .authenticationFailed(statusCode: statusCode))
            }
        }
    }

    func testCursorAuthModeSupportsSessionKeyOnlyNotBrowserOAuth() {
        XCTAssertEqual(ProviderAuthMode.supportedModes(for: "cursor"), [.apiKey, .sessionKey])
        XCTAssertTrue(ProviderAuthMode.supportsSessionKey(for: "cursor"))
        XCTAssertFalse(ProviderAuthMode.supportsBrowserOAuth(for: "cursor"))
        XCTAssertEqual(ProviderAuthMode.defaultMode(for: .localConfig, providerKey: "cursor"), .sessionKey)
        XCTAssertEqual(ProviderAuthMode.defaultMode(for: .sessionKey, providerKey: "cursor"), .sessionKey)
        XCTAssertEqual(ProviderAuthMode.defaultMode(for: .keychain, providerKey: "cursor"), .apiKey)
    }

    func testTokscaleServiceProbesCursorNativelyWithoutTokscaleCLI() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let jwt = makeTestJWT(subject: "auth0|user_probe_7")
        let cursorDB = dir.appending(component: "state.vscdb")
        try writeCursorStateDB(at: cursorDB, accessTokenValue: jwt)
        let cursorJSON = """
        {
          "membershipType": "pro",
          "billingCycleEnd": "2026-05-01T00:00:00Z",
          "individualUsage": { "plan": { "enabled": true, "used": 38, "limit": 100, "remaining": 62 } }
        }
        """
        let service = TokscaleService(
            keychain: DirectAPIMockKeychain(),
            localConfigURL: dir.appending(component: "missing.json"),
            cursorStateDBURL: cursorDB,
            environmentProvider: { [:] },
            shellWhichProvider: { _ in nil },
            isExecutableFile: { _ in false },
            commandRunner: { _, _, _, _ in
                XCTFail("Native Cursor probe must not invoke tokscale CLI")
                throw TokscaleError.binaryNotFound
            },
            directAPIResponseRunner: { request in
                XCTAssertEqual(request.url?.absoluteString, WebSessionQuotaPoller.cursorUsageSummaryURLString)
                return DirectAPIHTTPResponse(statusCode: 200, body: Data(cursorJSON.utf8))
            }
        )

        let done = expectation(description: "cursor probe completes")
        var probeResult: Result<ProviderConnectionProbeResult, Error>?
        service.testProviderConnection(forProvider: "cursor", authMode: .sessionKey) { result in
            probeResult = result
            done.fulfill()
        }
        wait(for: [done], timeout: 5)

        let probe = try XCTUnwrap(probeResult).get()
        XCTAssertEqual(probe.providerKey, "cursor")
        XCTAssertEqual(probe.source, .localConfig)
        XCTAssertEqual(probe.status, .connectedWithQuota)
        XCTAssertEqual(probe.quotas.first?.canonicalKey, "cursor")
    }

    func testPausedProfileSkipsCursorPollingAndRedactsSessionCookie() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let jwt = makeTestJWT(subject: "auth0|user_paused")
        let cursorDB = dir.appending(component: "state.vscdb")
        try writeCursorStateDB(at: cursorDB, accessTokenValue: jwt)

        let requestedURLs = LockedList<String>()
        let webResults = WebSessionQuotaPoller.pollAll(
            keychain: DirectAPIMockKeychain(),
            pausedProviderKeys: ["cursor"],
            runner: { request in
                requestedURLs.append(request.url?.absoluteString ?? "")
                return DirectAPIHTTPResponse(statusCode: 200, body: Data())
            },
            cursorStateDBURL: cursorDB
        )
        XCTAssertFalse(webResults.contains { $0.provider == "cursor" })
        XCTAssertTrue(requestedURLs.snapshot().isEmpty)

        let cookie = "WorkosCursorSessionToken=user_redact%3A%3Asecret_cookie_value_987654"
        let usageBody = #"{"membershipType":"pro","individualUsage":{"plan":{"used":1,"limit":10,"remaining":9}}}"#
        _ = try WebSessionQuotaPoller.fetchQuota(
            for: "cursor",
            credential: .sessionKey(cookie),
            runner: { _ in DirectAPIHTTPResponse(statusCode: 200, body: Data(usageBody.utf8)) }
        )
        XCTAssertFalse(ZMeterLogger.redact("Cookie: \(cookie)").contains(cookie))
    }
}

private extension CursorQuotaPollerTests {
    func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "CursorQuotaTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func makeTestJWT(subject: String) -> String {
        let header = base64URLEncode(#"{"alg":"HS256","typ":"JWT"}"#)
        let payload = base64URLEncode(#"{"sub":"\#(subject)","exp":1900000000}"#)
        return "\(header).\(payload).signature"
    }

    func base64URLEncode(_ text: String) -> String {
        Data(text.utf8)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    func writeCursorStateDB(at url: URL, accessTokenValue: String) throws {
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path(percentEncoded: false), &handle), SQLITE_OK)
        let database = try XCTUnwrap(handle)
        defer { sqlite3_close(database) }

        XCTAssertEqual(sqlite3_exec(database, "PRAGMA journal_mode=WAL;", nil, nil, nil), SQLITE_OK)
        let createSQL = "CREATE TABLE ItemTable (key TEXT UNIQUE ON CONFLICT REPLACE, value BLOB);"
        XCTAssertEqual(sqlite3_exec(database, createSQL, nil, nil, nil), SQLITE_OK)

        var stmt: OpaquePointer?
        let insertSQL = "INSERT INTO ItemTable (key, value) VALUES (?, ?);"
        XCTAssertEqual(sqlite3_prepare_v2(database, insertSQL, -1, &stmt, nil), SQLITE_OK)
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, 1, CursorLocalTokenReader.accessTokenItemKey, -1, transient)
        sqlite3_bind_text(stmt, 2, accessTokenValue, -1, transient)
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
    }
}
