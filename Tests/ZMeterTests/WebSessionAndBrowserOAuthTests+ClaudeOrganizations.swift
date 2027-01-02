import Combine
import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

extension WebSessionAndBrowserOAuthTests {
    func testClaudeParseOrganizationsAndChatWorkspaceDefaultRanking() {
        let json = """
        [
          {"uuid":"org-api-only-1111","name":"API Console","capabilities":["api"]},
          {"uuid":"org-chat-2222","name":"Acme Engineering","capabilities":["chat","claude_team"]},
          {"id":"12345678-abcd-ef00","capabilities":["chat"]},
          {"uuid":"org-chat-2222","name":"Duplicate Ignored","capabilities":["chat"]}
        ]
        """
        let orgs = WebSessionQuotaPoller.parseOrganizations(from: Data(json.utf8))
        XCTAssertEqual(orgs.count, 3)
        XCTAssertEqual(orgs[0].id, "org-api-only-1111")
        XCTAssertTrue(orgs[0].isAPIOnly)
        XCTAssertFalse(orgs[0].isChatCapable)
        XCTAssertEqual(orgs[0].displayLabel(chinese: false), "API Console (API only)")

        XCTAssertEqual(orgs[1].id, "org-chat-2222")
        XCTAssertTrue(orgs[1].isChatCapable)
        XCTAssertFalse(orgs[1].isAPIOnly)
        XCTAssertEqual(orgs[1].displayName, "Acme Engineering")

        XCTAssertEqual(orgs[2].id, "12345678-abcd-ef00")
        XCTAssertNil(orgs[2].name)
        XCTAssertEqual(orgs[2].displayName, "12345678")

        let defaultSelected = WebSessionQuotaPoller.selectOrganization(from: orgs, preferredID: nil)
        XCTAssertEqual(defaultSelected?.id, "org-chat-2222")

        let preferredSelected = WebSessionQuotaPoller.selectOrganization(from: orgs, preferredID: "org-api-only-1111")
        XCTAssertEqual(preferredSelected?.id, "org-api-only-1111")

        let missingFallback = WebSessionQuotaPoller.selectOrganization(from: orgs, preferredID: "org-deleted-9999")
        XCTAssertEqual(missingFallback?.id, "org-chat-2222")
    }

    func testClaudePreferredOrganizationRoutingAndMissingUUIDFallback() throws {
        WebSessionQuotaPoller.clearOrganizationCache()
        let runner = makeMultiOrgClaudeRunner()

        let explicitQuota = try WebSessionQuotaPoller.fetchQuota(
            for: "claude",
            credential: .sessionKey("sk-ant-sid01-multi-org"),
            preferredClaudeOrganizationID: "org-team",
            runner: runner
        )
        XCTAssertEqual(explicitQuota.sessionRemainingPercent ?? 0, 85, accuracy: 0.01)

        let missingSavedQuota = try WebSessionQuotaPoller.fetchQuota(
            for: "claude",
            credential: .sessionKey("sk-ant-sid01-multi-org"),
            preferredClaudeOrganizationID: "org-gone",
            runner: runner
        )
        XCTAssertEqual(missingSavedQuota.sessionRemainingPercent ?? 0, 58, accuracy: 0.01)
    }

    func testClaudePreferredOrganizationFallsBackOnHTTP403And404() throws {
        WebSessionQuotaPoller.clearOrganizationCache()
        for statusCode in [403, 404] {
            let runner = makeMultiOrgClaudeRunner(teamUsageStatus: statusCode)
            let quota = try WebSessionQuotaPoller.fetchQuota(
                for: "claude",
                credential: .sessionKey("sk-ant-sid01-fallback-\(statusCode)"),
                preferredClaudeOrganizationID: "org-team",
                runner: runner
            )
            XCTAssertEqual(quota.sessionRemainingPercent ?? 0, 58, accuracy: 0.01)
        }
    }

    func testClaudeOrganizationCacheInvalidatesOnHTTP401And403() throws {
        WebSessionQuotaPoller.clearOrganizationCache()
        let state = ClaudeOrgCacheTestState()
        let key = "sk-ant-sid01-cache-invalidation"

        _ = try WebSessionQuotaPoller.fetchQuota(for: "claude", credential: .sessionKey(key), runner: state.runner)
        _ = try WebSessionQuotaPoller.fetchQuota(for: "claude", credential: .sessionKey(key), runner: state.runner)
        XCTAssertEqual(state.orgFetchCount, 1)

        state.setUsageStatus(401)
        XCTAssertThrowsError(
            try WebSessionQuotaPoller.fetchQuota(for: "claude", credential: .sessionKey(key), runner: state.runner)
        )
        state.setUsageStatus(200)
        _ = try WebSessionQuotaPoller.fetchQuota(for: "claude", credential: .sessionKey(key), runner: state.runner)
        XCTAssertEqual(state.orgFetchCount, 2)

        state.setUsageStatus(403)
        XCTAssertThrowsError(
            try WebSessionQuotaPoller.fetchQuota(for: "claude", credential: .sessionKey(key), runner: state.runner)
        )
        state.setUsageStatus(200)
        _ = try WebSessionQuotaPoller.fetchQuota(for: "claude", credential: .sessionKey(key), runner: state.runner)
        XCTAssertEqual(state.orgFetchCount, 3)
    }

    func testQuotaDisplaySettingsClaudeOrganizationIDRoundTripAndBackwardCompatibility() throws {
        let legacyJSON = Data(#"{"statusBarStyle":"rings","hasCustomized":false}"#.utf8)
        let decodedLegacy = try JSONDecoder().decode(QuotaDisplaySettings.self, from: legacyJSON)
        XCTAssertNil(decodedLegacy.claudeOrganizationID)

        var settings = QuotaDisplaySettings.default
        settings.setClaudeOrganizationID("  org-selected-123  ")
        XCTAssertEqual(settings.claudeOrganizationID, "org-selected-123")

        let encoded = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(QuotaDisplaySettings.self, from: encoded)
        XCTAssertEqual(decoded.claudeOrganizationID, "org-selected-123")
    }

    @MainActor
    func testStoreDiscoversSelectsAndClearsClaudeOrganizations() async throws {
        WebSessionQuotaPoller.clearOrganizationCache()
        let keychain = InMemoryWebSessionKeychain()
        let suiteName = "ZMeterTests.ClaudeOrgStore.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let service = makeMultiOrgClaudeStoreService(keychain: keychain, defaults: defaults)
        let store = Store(service: service, defaults: defaults)
        let probeDone = expectation(description: "session key save & probe finishes")
        let sub = store.settingsStore.$isTestingAPIKey
            .dropFirst()
            .filter { !$0 }
            .first()
            .sink { _ in probeDone.fulfill() }

        let saved = await store.saveAndTestSessionKey("sk-ant-sid01-org-picker", forProvider: "claude")
        XCTAssertTrue(saved)
        await fulfillment(of: [probeDone], timeout: 5)
        sub.cancel()

        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(store.claudeOrganizations.map(\.id), ["org-api", "org-personal", "org-team"])
        XCTAssertEqual(store.resolvedClaudeOrganizationID, "org-personal")

        store.selectClaudeOrganization("org-team")
        XCTAssertEqual(store.quotaSettings.claudeOrganizationID, "org-team")
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(
            store.quotas.first { $0.canonicalKey == "claude" }?.sessionRemainingPercent ?? 0,
            85,
            accuracy: 0.01
        )

        store.clearSavedSessionKey(forProvider: "claude")
        XCTAssertTrue(store.claudeOrganizations.isEmpty)
        XCTAssertNil(store.quotaSettings.claudeOrganizationID)
    }

    private func makeMultiOrgClaudeRunner(teamUsageStatus: Int = 200) -> DirectAPIHTTPTransport.ResponseRunner {
        let orgsJSON = """
        [
          {"uuid":"org-api","name":"API Console","capabilities":["api"]},
          {"uuid":"org-personal","name":"Personal","capabilities":["chat","claude_pro"]},
          {"uuid":"org-team","name":"Acme Engineering","capabilities":["chat","claude_team"]}
        ]
        """
        return { request in
            let url = request.url?.absoluteString ?? ""
            if url.hasSuffix("/api/organizations") {
                return DirectAPIHTTPResponse(statusCode: 200, body: Data(orgsJSON.utf8))
            }
            if url.hasSuffix("/api/organizations/org-team/usage") {
                if teamUsageStatus != 200 {
                    return DirectAPIHTTPResponse(statusCode: teamUsageStatus, body: Data())
                }
                return DirectAPIHTTPResponse(statusCode: 200, body: Data(#"{"five_hour":{"utilization":15}}"#.utf8))
            }
            if url.hasSuffix("/api/organizations/org-personal/usage") {
                return DirectAPIHTTPResponse(statusCode: 200, body: Data(#"{"five_hour":{"utilization":42}}"#.utf8))
            }
            return DirectAPIHTTPResponse(statusCode: 404, body: Data())
        }
    }

    private func makeMultiOrgClaudeStoreService(
        keychain: APIKeyStoring,
        defaults: UserDefaults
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
            directAPIResponseRunner: makeMultiOrgClaudeRunner()
        )
    }
}

private final class ClaudeOrgCacheTestState: @unchecked Sendable {
    private let lock = NSLock()
    private var storedOrgFetchCount = 0
    private var storedUsageStatus = 200

    var orgFetchCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return storedOrgFetchCount
    }

    func setUsageStatus(_ code: Int) {
        lock.lock()
        storedUsageStatus = code
        lock.unlock()
    }

    lazy var runner: DirectAPIHTTPTransport.ResponseRunner = { [weak self] request in
        guard let self else { return DirectAPIHTTPResponse(statusCode: 500, body: Data()) }
        let url = request.url?.absoluteString ?? ""
        if url.hasSuffix("/api/organizations") {
            lock.lock()
            storedOrgFetchCount += 1
            lock.unlock()
            return DirectAPIHTTPResponse(
                statusCode: 200,
                body: Data(#"[{"uuid":"org-cache","name":"Personal","capabilities":["chat"]}]"#.utf8)
            )
        }
        lock.lock()
        let code = storedUsageStatus
        lock.unlock()
        if code == 200 {
            return DirectAPIHTTPResponse(statusCode: 200, body: Data(#"{"five_hour":{"utilization":10}}"#.utf8))
        }
        return DirectAPIHTTPResponse(statusCode: code, body: Data())
    }
}
