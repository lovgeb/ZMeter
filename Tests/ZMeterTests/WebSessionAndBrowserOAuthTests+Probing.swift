import Combine
import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

extension WebSessionAndBrowserOAuthTests {
    func testCookieHeaderNormalizationAndEphemeralConfig() {
        let ephemeral = ProviderConnectionProbe.makeEphemeralSessionConfiguration()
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
        let sub = store.$isTestingAPIKey
            .dropFirst()
            .filter { !$0 }
            .first()
            .sink { _ in done.fulfill() }

        let saved = await store.saveAndTestSessionKey("sk-ant-sid01-store-test", forProvider: "claude")
        XCTAssertTrue(saved)
        await fulfillment(of: [done], timeout: 5)
        sub.cancel()

        XCTAssertEqual(store.keySource(forProvider: "claude"), .sessionKey)
        XCTAssertEqual(store.statusNotice(forProvider: "claude")?.kind, .success)
        XCTAssertEqual(
            store.quotas.first { $0.canonicalKey == "claude" }?.sessionRemainingPercent ?? 0,
            90,
            accuracy: 0.01
        )
    }
}
