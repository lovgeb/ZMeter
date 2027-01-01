import Combine
import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

extension WebSessionAndBrowserOAuthTests {
    func testCookieHeaderNormalizationAndEphemeralConfig() {
        let ephemeral = DirectAPIHTTPTransport.makeSessionConfiguration()
        XCTAssertFalse(ephemeral.httpShouldSetCookies)
        XCTAssertNil(ephemeral.httpCookieStorage)

        let normalizedRaw = WebSessionQuotaPoller.normalizeCookieHeader(
            raw: "  sk-ant-sid01-abc123\r\n",
            providerKey: "claude"
        )
        XCTAssertEqual(normalizedRaw, "sessionKey=sk-ant-sid01-abc123")

        let normalizedHeader = WebSessionQuotaPoller.normalizeCookieHeader(
            raw: "Cookie: sessionKey=sk-ant-sid01-xyz; cf_clearance=ok",
            providerKey: "claude"
        )
        XCTAssertEqual(normalizedHeader, "sessionKey=sk-ant-sid01-xyz; cf_clearance=ok")
    }

    func testClaudeOrgDiscoveryProbeAndHTTP401AuthFailure() throws {
        let captured = CapturedRequestsBox()
        let probeResult = ProviderConnectionProbe.probeWebSession(
            providerKey: "claude",
            credential: .sessionKey("sk-ant-sid01-live-cookie"),
            runner: { request in
                captured.append(request)
                let urlString = request.url?.absoluteString ?? ""
                if urlString.hasSuffix("/api/organizations") {
                    return DirectAPIHTTPResponse(statusCode: 200, body: Data(#"[{"uuid":"org-123"}]"#.utf8))
                }
                if urlString.hasSuffix("/api/organizations/org-123/usage") {
                    let usage = """
                    {"five_hour":{"utilization":28.5,"resets_at":"2026-12-30T05:00:00Z"},
                     "seven_day":{"utilization":40.0,"resets_at":"2027-01-05T00:00:00Z"}}
                    """
                    return DirectAPIHTTPResponse(statusCode: 200, body: Data(usage.utf8))
                }
                return DirectAPIHTTPResponse(statusCode: 404, body: Data())
            }
        )

        let result = try probeResult.get()
        XCTAssertEqual(result.status, .connectedWithQuota)
        XCTAssertEqual(result.source, .sessionKey)
        XCTAssertEqual(result.quotas.first?.canonicalKey, "claude")
        XCTAssertEqual(result.quotas.first?.sessionRemainingPercent ?? 0, 71.5, accuracy: 0.01)
        XCTAssertEqual(result.quotas.first?.weeklyRemainingPercent ?? 0, 60.0, accuracy: 0.01)

        let requests = captured.snapshot()
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests[0].value(forHTTPHeaderField: "Cookie"), "sessionKey=sk-ant-sid01-live-cookie")
        XCTAssertFalse(requests[0].httpShouldHandleCookies)

        let expiredResult = ProviderConnectionProbe.probeWebSession(
            providerKey: "codex",
            credential: .oauthToken(OAuthTokenPayload(accessToken: "expired-oauth-token")),
            runner: { _ in DirectAPIHTTPResponse(statusCode: 401, body: Data()) }
        )
        if case let .failure(error) = expiredResult {
            XCTAssertEqual(error as? ProviderConnectionTestError, .authenticationFailed(statusCode: 401))
        } else {
            XCTFail("Expected authenticationFailed for HTTP 401")
        }
    }

    func testFetchQuotaReturnsWebSessionQuotasWithoutInstalledCLIs() throws {
        let keychain = InMemoryWebSessionKeychain()
        XCTAssertTrue(keychain.saveOAuthToken(
            OAuthTokenPayload(accessToken: "claude-oauth-live-token"),
            forProvider: "claude"
        ))

        let suiteName = "ZMeterTests.WebSessionFetch.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let service = TokscaleService(
            keychain: keychain,
            localConfigURL: URL(filePath: "/tmp/nonexistent-zmeter-config.json"),
            userDefaults: defaults,
            tokscaleCandidatePaths: [],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            environmentProvider: { [:] },
            shellWhichProvider: { _ in nil },
            directAPIResponseRunner: { request in
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer claude-oauth-live-token")
                let json = """
                {"five_hour":{"utilization":20,"resets_at":"2026-12-30T05:00:00Z"},
                 "seven_day":{"utilization":15,"resets_at":"2027-01-05T00:00:00Z"}}
                """
                return DirectAPIHTTPResponse(statusCode: 200, body: Data(json.utf8))
            }
        )

        let exp = expectation(description: "fetchQuota completes with web session quota")
        var fetched: Result<QuotaFetchResult, Error>?
        service.fetchQuota { result in
            fetched = result
            exp.fulfill()
        }
        wait(for: [exp], timeout: 5)

        let quotaResult = try XCTUnwrap(fetched).get()
        XCTAssertEqual(quotaResult.quotas.count, 1)
        XCTAssertEqual(quotaResult.quotas.first?.canonicalKey, "claude")
        XCTAssertEqual(quotaResult.quotas.first?.sessionRemainingPercent ?? 0, 80, accuracy: 0.01)
        XCTAssertTrue(quotaResult.sourceHealth.contains {
            $0.source == .webSession(provider: "claude") && $0.status == .healthy
        })

        let encoded = try JSONEncoder().encode(QuotaSource.webSession(provider: "claude"))
        let decoded = try JSONDecoder().decode(QuotaSource.self, from: encoded)
        XCTAssertEqual(decoded, .webSession(provider: "claude"))
    }

    @MainActor
    func testStoreSaveSessionKeyRunsProbeAndUpdatesStatusBadge() async throws {
        let keychain = InMemoryWebSessionKeychain()
        let suiteName = "ZMeterTests.StoreSession.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let service = TokscaleService(
            keychain: keychain,
            localConfigURL: URL(filePath: "/tmp/nonexistent-zmeter-config.json"),
            userDefaults: defaults,
            tokscaleCandidatePaths: [],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            environmentProvider: { [:] },
            shellWhichProvider: { _ in nil },
            directAPIResponseRunner: { request in
                let url = request.url?.absoluteString ?? ""
                if url.hasSuffix("/api/organizations") {
                    return DirectAPIHTTPResponse(statusCode: 200, body: Data(#"[{"uuid":"org-store"}]"#.utf8))
                }
                let usage = #"{"five_hour":{"utilization":10},"seven_day":{"utilization":25}}"#
                return DirectAPIHTTPResponse(statusCode: 200, body: Data(usage.utf8))
            }
        )

        let store = Store(service: service, defaults: defaults)
        let done = expectation(description: "session key save & probe finishes")
        let sub = store.settingsStore.$isTestingAPIKey
            .dropFirst()
            .filter { !$0 }
            .first()
            .sink { _ in done.fulfill() }

        let saved = await store.saveAndTestSessionKey("sk-ant-sid01-store-test", forProvider: "claude")
        XCTAssertTrue(saved)
        await fulfillment(of: [done], timeout: 5)
        sub.cancel()

        XCTAssertEqual(store.keySource(forProvider: "claude"), .sessionKey)
        XCTAssertFalse(store.hasKeychainKey(forProvider: "claude"))
        XCTAssertTrue(store.hasSessionKeyInKeychain(forProvider: "claude"))
        XCTAssertEqual(store.statusNotice(forProvider: "claude")?.kind, .success)
        XCTAssertEqual(
            store.quotas.first { $0.canonicalKey == "claude" }?.sessionRemainingPercent ?? 0,
            90,
            accuracy: 0.01
        )
    }

    func testUnsupportedProvidersAndEmptyPayloadsAreRejectedInsteadOfHealthy() throws {
        XCTAssertTrue(ProviderAuthMode.supportsSessionKey(for: "cursor"))
        XCTAssertFalse(ProviderAuthMode.supportsBrowserOAuth(for: "cursor"))
        XCTAssertFalse(ProviderAuthMode.supportsSessionKey(for: "minimax"))

        XCTAssertThrowsError(try WebSessionQuotaPoller.fetchQuota(
            for: "minimax",
            credential: .sessionKey("minimax-session"),
            runner: { _ in DirectAPIHTTPResponse(statusCode: 200, body: Data("<html>login</html>".utf8)) }
        ))

        XCTAssertThrowsError(try WebSessionQuotaPoller.parseClaudeUsageResponse(Data("{}".utf8)))
        XCTAssertThrowsError(try WebSessionQuotaPoller.parseCodexUsageResponse(Data("{}".utf8)))
    }

    func testExpiredOAuthTokenRefreshesAutomaticallyAndPersistsToKeychain() throws {
        let keychain = InMemoryWebSessionKeychain()
        let expired = OAuthTokenPayload(
            accessToken: "expired-access",
            refreshToken: "live-refresh-token",
            expiresAt: Date(timeIntervalSince1970: 1000)
        )
        XCTAssertTrue(keychain.saveOAuthToken(expired, forProvider: "claude"))

        let refreshed = try WebSessionQuotaPoller.refreshOAuthCredentialIfNeeded(
            for: "claude",
            credential: .oauthToken(expired),
            keychain: keychain,
            now: Date(timeIntervalSince1970: 2000),
            runner: { request in
                XCTAssertEqual(request.httpMethod, "POST")
                let json = #"{"access_token":"fresh-access","expires_in":3600}"#
                return DirectAPIHTTPResponse(statusCode: 200, body: Data(json.utf8))
            }
        )
        if case let .oauthToken(payload) = refreshed {
            XCTAssertEqual(payload.accessToken, "fresh-access")
            XCTAssertEqual(payload.refreshToken, "live-refresh-token")
            XCTAssertEqual(keychain.readOAuthToken(forProvider: "claude")?.accessToken, "fresh-access")
        } else {
            XCTFail("Expected refreshed OAuth token payload")
        }
    }

    @MainActor
    func testCoexistingCredentialsProbeTargetedModeAndRemovalClearsAllSlots() async throws {
        let keychain = InMemoryWebSessionKeychain()
        XCTAssertTrue(keychain.saveKey("sk-ant-api-existing", account: KeychainStore.providerAccount(for: "claude")))
        let suiteName = "ZMeterTests.CoexistingCreds.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let captured = CapturedRequestsBox()
        let service = makeWebSessionTestService(keychain: keychain, defaults: defaults, captured: captured)
        let store = Store(service: service, defaults: defaults)
        store.providerKeySources["claude"] = .keychain
        store.providerKeychainPresence["claude"] = true

        let done = expectation(description: "session key probe completes while API key exists")
        let sub = store.settingsStore.$isTestingAPIKey.dropFirst().filter { !$0 }.first().sink { _ in done.fulfill() }
        let saved = await store.saveAndTestSessionKey("sk-ant-sid01-coexist", forProvider: "claude")
        XCTAssertTrue(saved)
        await fulfillment(of: [done], timeout: 5)
        sub.cancel()

        let firstCookie = captured.snapshot().first?.value(forHTTPHeaderField: "Cookie")
        XCTAssertEqual(firstCookie, "sessionKey=sk-ant-sid01-coexist")
        XCTAssertTrue(store.hasKeychainKey(forProvider: "claude"))
        XCTAssertTrue(store.hasSessionKeyInKeychain(forProvider: "claude"))
        XCTAssertEqual(store.keySource(forProvider: "claude"), .keychain)

        XCTAssertTrue(keychain.saveOAuthToken(OAuthTokenPayload(accessToken: "oauth-to-clear"), forProvider: "claude"))
        store.updateWebCredentialPresence(for: "claude", hasOAuthToken: true)
        store.setSessionKeyDraft("draft-session", forProvider: "claude")
        store.setOAuthCallbackDraft("draft-callback", forProvider: "claude")

        store.removeAddedProviderKey("claude")
        try await Task.sleep(nanoseconds: 200_000_000)

        XCTAssertNil(keychain.readKey(account: KeychainStore.providerAccount(for: "claude")))
        XCTAssertNil(keychain.readSessionKey(forProvider: "claude"))
        XCTAssertNil(keychain.readOAuthToken(forProvider: "claude"))
        XCTAssertEqual(store.sessionKeyDraft(forProvider: "claude"), "")
        XCTAssertEqual(store.oauthCallbackDraft(forProvider: "claude"), "")
    }

    func testAsyncWebSessionKeychainCompletionCallbacksReturnExpectedState() throws {
        let keychain = InMemoryWebSessionKeychain()
        let suiteName = "ZMeterTests.AsyncWebSessionKeychain.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let service = makeWebSessionTestService(keychain: keychain, defaults: defaults, captured: CapturedRequestsBox())
        let saveSessionExp = expectation(description: "saveSessionKeyToKeychain completes")
        service.saveSessionKeyToKeychain("sk-ant-sid01-async", forProvider: "claude") { saved, state in
            XCTAssertTrue(saved)
            XCTAssertEqual(state, APIKeyState(source: .sessionKey, hasKeychainKey: false))
            saveSessionExp.fulfill()
        }
        wait(for: [saveSessionExp], timeout: 5)

        let saveOAuthExp = expectation(description: "saveOAuthTokenToKeychain completes")
        let payload = OAuthTokenPayload(accessToken: "claude-oauth-async-token")
        service.saveOAuthTokenToKeychain(payload, forProvider: "claude") { saved, state in
            XCTAssertTrue(saved)
            XCTAssertEqual(state, APIKeyState(source: .oauthToken, hasKeychainKey: false))
            saveOAuthExp.fulfill()
        }
        wait(for: [saveOAuthExp], timeout: 5)

        let deleteOAuthExp = expectation(description: "deleteOAuthTokenFromKeychain completes")
        service.deleteOAuthTokenFromKeychain(forProvider: "claude") { deleted, state in
            XCTAssertTrue(deleted)
            XCTAssertEqual(state, APIKeyState(source: .sessionKey, hasKeychainKey: false))
            deleteOAuthExp.fulfill()
        }
        wait(for: [deleteOAuthExp], timeout: 5)

        let deleteSessionExp = expectation(description: "deleteSessionKeyFromKeychain completes")
        service.deleteSessionKeyFromKeychain(forProvider: "claude") { deleted, state in
            XCTAssertTrue(deleted)
            XCTAssertEqual(state, APIKeyState(source: .none, hasKeychainKey: false))
            deleteSessionExp.fulfill()
        }
        wait(for: [deleteSessionExp], timeout: 5)
    }

    private func makeWebSessionTestService(
        keychain: APIKeyStoring,
        defaults: UserDefaults,
        captured: CapturedRequestsBox
    ) -> TokscaleService {
        TokscaleService(
            keychain: keychain,
            localConfigURL: URL(filePath: "/tmp/nonexistent-zmeter-config.json"),
            userDefaults: defaults,
            tokscaleCandidatePaths: [],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            environmentProvider: { [:] },
            shellWhichProvider: { _ in nil },
            directAPIResponseRunner: { request in
                captured.append(request)
                let url = request.url?.absoluteString ?? ""
                if url.hasSuffix("/api/organizations") {
                    return DirectAPIHTTPResponse(statusCode: 200, body: Data(#"[{"uuid":"org-coexist"}]"#.utf8))
                }
                return DirectAPIHTTPResponse(statusCode: 200, body: Data(#"{"five_hour":{"utilization":20}}"#.utf8))
            }
        )
    }
}
