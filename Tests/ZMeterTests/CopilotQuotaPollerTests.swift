import Foundation
import XCTest
@testable import ZMeterCore
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

final class CopilotQuotaPollerTests: XCTestCase {
    func testCopilotQuotaParsingPremiumChatAndResetDate() throws {
        let json = """
        {
          "copilot_plan": "pro",
          "quota_reset_date": "2026-05-01T00:00:00Z",
          "quota_snapshots": {
            "premium_interactions": {
              "entitlement": 300,
              "remaining": 222,
              "percent_remaining": 74.0,
              "unlimited": false
            },
            "chat": {
              "entitlement": 500,
              "remaining": 460,
              "percent_remaining": 92.0,
              "unlimited": false
            }
          }
        }
        """
        let quota = try DirectAPIBalancePoller.parseCopilotQuota(data: Data(json.utf8))
        XCTAssertEqual(quota.canonicalKey, "copilot")
        XCTAssertEqual(quota.provider, "Copilot")
        XCTAssertEqual(quota.plan, "Pro")
        XCTAssertEqual(quota.metrics.count, 2)
        XCTAssertEqual(quota.metrics[0].label, "Premium")
        XCTAssertEqual(quota.metrics[0].remainingPercent ?? 0, 74.0, accuracy: 0.01)
        XCTAssertNil(quota.metrics[0].remainingLabel)
        XCTAssertNotNil(quota.metrics[0].resetsAt)
        XCTAssertEqual(quota.metrics[1].label, "Chat")
        XCTAssertEqual(quota.metrics[1].remainingPercent ?? 0, 92.0, accuracy: 0.01)
        XCTAssertNil(quota.metrics[1].remainingLabel)
        XCTAssertNotNil(quota.metrics[1].resetsAt)
    }

    func testCopilotFetchSendsGitHubHeadersAndRejectsAuthErrors() throws {
        let capturedRequests = LockedList<URLRequest>()
        let body = """
        {
          "copilot_plan": "individual",
          "quota_reset_date": "2026-05-01",
          "quota_snapshots": {
            "premium_interactions": { "percent_remaining": 80 }
          }
        }
        """
        let token = "gho_copilot_test_token_123456"
        let quota = try DirectAPIBalancePoller.fetchBalance(
            for: "copilot",
            apiKey: token,
            runner: { request in
                capturedRequests.append(request)
                return DirectAPIHTTPResponse(statusCode: 200, body: Data(body.utf8))
            }
        )
        XCTAssertEqual(quota.canonicalKey, "copilot")
        XCTAssertEqual(quota.plan, "Pro")
        let request = try XCTUnwrap(capturedRequests.snapshot().first)
        XCTAssertEqual(request.url?.absoluteString, DirectAPIBalancePoller.copilotUserURLString)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(token)")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Github-Api-Version"), "2025-04-01")
        XCTAssertFalse(request.httpShouldHandleCookies)

        for statusCode in [401, 403] {
            XCTAssertThrowsError(try DirectAPIBalancePoller.fetchBalance(
                for: "copilot",
                apiKey: token,
                runner: { _ in DirectAPIHTTPResponse(statusCode: statusCode, body: Data()) }
            )) { error in
                XCTAssertEqual(error as? DirectAPIBalanceError, .authenticationFailed(statusCode: statusCode))
            }
        }
    }

    func testCopilotCredentialResolutionPriorityOrder() {
        let keychain = DirectAPIMockKeychain()
        let missingConfig = FileManager.default.temporaryDirectory
            .appending(component: "missing-config-\(UUID().uuidString).json")

        let fromGH = ProviderCredentialRegistry.resolveCredential(
            for: "copilot",
            keychain: keychain,
            environment: [:],
            localConfigURL: missingConfig,
            ghAuthTokenProvider: { "gho_from_cli_fallback" }
        )
        XCTAssertEqual(fromGH.key, "gho_from_cli_fallback")
        XCTAssertEqual(fromGH.source, .localConfig)

        let fromCopilotEnv = ProviderCredentialRegistry.resolveCredential(
            for: "copilot",
            keychain: keychain,
            environment: ["COPILOT_API_KEY": "gho_from_copilot_env"],
            localConfigURL: missingConfig,
            ghAuthTokenProvider: { "gho_from_cli_fallback" }
        )
        XCTAssertEqual(fromCopilotEnv.key, "gho_from_copilot_env")
        XCTAssertEqual(fromCopilotEnv.source, .environment)

        let fromGitHubEnv = ProviderCredentialRegistry.resolveCredential(
            for: "copilot",
            keychain: keychain,
            environment: [
                "GITHUB_TOKEN": "gho_from_github_env",
                "COPILOT_API_KEY": "gho_from_copilot_env"
            ],
            localConfigURL: missingConfig,
            ghAuthTokenProvider: { "gho_from_cli_fallback" }
        )
        XCTAssertEqual(fromGitHubEnv.key, "gho_from_github_env")
        XCTAssertEqual(fromGitHubEnv.source, .environment)
    }

    func testCopilotEnvironmentAndLocalConfigTakePrecedenceOverKeychain() {
        let keychain = DirectAPIMockKeychain()
        let missingConfig = FileManager.default.temporaryDirectory
            .appending(component: "missing-config-\(UUID().uuidString).json")
        XCTAssertTrue(keychain.saveKey("gho_from_keychain", account: KeychainStore.providerAccount(for: "copilot")))

        let envWinsOverKeychain = ProviderCredentialRegistry.resolveCredential(
            for: "copilot",
            keychain: keychain,
            environment: ["GITHUB_TOKEN": "gho_from_github_env"],
            localConfigURL: missingConfig,
            ghAuthTokenProvider: { "gho_from_cli_fallback" }
        )
        XCTAssertEqual(envWinsOverKeychain.key, "gho_from_github_env")
        XCTAssertEqual(envWinsOverKeychain.source, .environment)

        let localWinsOverKeychain = ProviderCredentialRegistry.resolveCredential(
            for: "copilot",
            keychain: keychain,
            environment: [:],
            localConfigURL: missingConfig,
            ghAuthTokenProvider: { "gho_from_cli_fallback" }
        )
        XCTAssertEqual(localWinsOverKeychain.key, "gho_from_cli_fallback")
        XCTAssertEqual(localWinsOverKeychain.source, .localConfig)

        let fromKeychain = ProviderCredentialRegistry.resolveCredential(
            for: "copilot",
            keychain: keychain,
            environment: [:],
            localConfigURL: missingConfig,
            ghAuthTokenProvider: { nil }
        )
        XCTAssertEqual(fromKeychain.key, "gho_from_keychain")
        XCTAssertEqual(fromKeychain.source, .keychain)
    }

    func testTokscaleServiceProbesCopilotNativelyWithoutTokscaleCLI() throws {
        let missingConfig = FileManager.default.temporaryDirectory
            .appending(component: "copilot-probe-\(UUID().uuidString).json")
        let copilotJSON = """
        {
          "copilot_plan": "pro",
          "quota_reset_date": "2026-05-01T00:00:00Z",
          "quota_snapshots": { "premium_interactions": { "percent_remaining": 74.0 } }
        }
        """
        let service = TokscaleService(
            keychain: DirectAPIMockKeychain(),
            localConfigURL: missingConfig,
            ghAuthTokenProvider: { "gho_probe_token_abc123" },
            environmentProvider: { [:] },
            shellWhichProvider: { _ in nil },
            isExecutableFile: { _ in false },
            commandRunner: { _, _, _, _ in
                XCTFail("Native Copilot probe must not invoke tokscale CLI")
                throw TokscaleError.binaryNotFound
            },
            directAPIResponseRunner: { request in
                XCTAssertEqual(request.url?.absoluteString, DirectAPIBalancePoller.copilotUserURLString)
                return DirectAPIHTTPResponse(statusCode: 200, body: Data(copilotJSON.utf8))
            }
        )

        let done = expectation(description: "copilot probe completes")
        var probeResult: Result<ProviderConnectionProbeResult, Error>?
        service.testProviderConnection(forProvider: "copilot", authMode: .apiKey) { result in
            probeResult = result
            done.fulfill()
        }
        wait(for: [done], timeout: 5)

        let probe = try XCTUnwrap(probeResult).get()
        XCTAssertEqual(probe.providerKey, "copilot")
        XCTAssertEqual(probe.source, .localConfig)
        XCTAssertEqual(probe.status, .connectedWithQuota)
        XCTAssertEqual(probe.quotas.first?.canonicalKey, "copilot")
    }

    func testPausedProfileSkipsCopilotPollingAndRedactsResolvedToken() {
        let keychain = DirectAPIMockKeychain()
        let missingConfig = FileManager.default.temporaryDirectory
            .appending(component: "paused-copilot-\(UUID().uuidString).json")
        let requestedURLs = LockedList<String>()

        let results = DirectAPIBalancePoller.pollAll(
            keychain: keychain,
            environment: ["GITHUB_TOKEN": "gho_paused_token"],
            localConfigURL: missingConfig,
            pausedProviderKeys: ["copilot"],
            runner: { request in
                requestedURLs.append(request.url?.absoluteString ?? "")
                return DirectAPIHTTPResponse(statusCode: 200, body: Data())
            }
        )
        XCTAssertFalse(results.contains { $0.provider == "copilot" })
        XCTAssertTrue(requestedURLs.snapshot().isEmpty)

        let token = "gho_secret_redaction_check_987654"
        let resolved = ProviderCredentialRegistry.resolveCredential(
            for: "copilot",
            keychain: keychain,
            environment: [:],
            localConfigURL: missingConfig,
            ghAuthTokenProvider: { token }
        )
        XCTAssertEqual(resolved.key, token)
        XCTAssertFalse(ZMeterLogger.redact("Authorization: Bearer \(token)").contains(token))
    }

    func testMakeAuthorizedRequestPreservesDefaultCookieHandlingAndIsolatedServiceSkipsHostFallbacks() throws {
        let url = try XCTUnwrap(URL(string: "https://api.example.com/v1/quota"))
        let defaultCookies = URLRequest(url: url).httpShouldHandleCookies
        let defaultRequest = DirectAPIBalancePoller.makeAuthorizedRequest(url: url, apiKey: "sk-default")
        XCTAssertEqual(defaultRequest.httpShouldHandleCookies, defaultCookies)

        let noCookieRequest = DirectAPIBalancePoller.makeAuthorizedRequest(
            url: url,
            apiKey: "sk-copilot",
            httpShouldHandleCookies: false
        )
        XCTAssertFalse(noCookieRequest.httpShouldHandleCookies)

        let isolated = TokscaleService(
            keychain: DirectAPIMockKeychain(),
            shellWhichProvider: { _ in nil },
            isExecutableFile: { _ in false }
        )
        XCTAssertNil(isolated.cursorStateDBURL)
        XCTAssertNil(isolated.ghAuthTokenProvider)
        XCTAssertTrue(isolated.environmentProvider().isEmpty)
    }
}
