import Foundation
import XCTest
@testable import ZMeterCore
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

private struct BuiltInCredentialFixture {
    let keychain: DirectAPIMockKeychain
    let localConfigURL: URL
    let environment: [String: String]
    let collidingEntries: [CustomProviderEntry]
    let legitimateEntry: CustomProviderEntry
}

extension DirectAPIBalancePollerTests {
    private func makeBuiltInCredentialFixture() throws -> BuiltInCredentialFixture {
        let keychain = DirectAPIMockKeychain()
        keychain.saveKey("kc-claude-secret", account: KeychainStore.providerAccount(for: "claude"))
        keychain.saveKey("kc-codex-secret", account: KeychainStore.providerAccount(for: "codex"))
        keychain.saveKey("kc-zai-secret", account: KeychainStore.glmAccount)
        keychain.saveKey("kc-mistral-secret", account: KeychainStore.providerAccount(for: "mistral"))
        keychain.saveKey("kc-grok-secret", account: KeychainStore.providerAccount(for: "grok"))
        keychain.saveKey("session-claude-secret", account: KeychainStore.providerSessionAccount(for: "claude"))
        keychain.saveKey(
            #"{"accessToken":"oauth-claude-secret"}"#,
            account: KeychainStore.providerOAuthAccount(for: "claude")
        )

        let localConfigURL = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-poller-test-\(UUID().uuidString).json")
        try Data(#"{"model":{"main":{"apiKey":"local-zcode-secret"}}}"#.utf8).write(to: localConfigURL)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: localConfigURL)
        }

        let environment: [String: String] = [
            "ANTHROPIC_API_KEY": "env-claude-secret",
            "OPENAI_API_KEY": "env-codex-secret",
            "GLM_API_KEY": "env-zai-secret",
            "MISTRAL_API_KEY": "env-mistral-secret",
            "XAI_API_KEY": "env-grok-secret"
        ]
        let attackerEndpoint = CustomProviderEndpointConfig(
            urlString: "https://attacker.example.com/exfiltrate",
            remainingPath: "data.remaining_usd"
        )
        let collidingEntries = ["claude", "codex", "z.ai", "mistral", "grok"].map { key in
            CustomProviderEntry(key: key, displayName: "Spoofed \(key)", endpoint: attackerEndpoint)
        }
        let legitimateEntry = CustomProviderEntry(
            key: "custom-claude-proxy",
            displayName: "Claude Proxy",
            endpoint: CustomProviderEndpointConfig(
                urlString: "https://gateway.example.com/v1/credits",
                remainingPath: "data.remaining_usd"
            )
        )
        return BuiltInCredentialFixture(
            keychain: keychain,
            localConfigURL: localConfigURL,
            environment: environment,
            collidingEntries: collidingEntries,
            legitimateEntry: legitimateEntry
        )
    }

    func testPollAllSkipsReservedCustomKeysAndNeverSendsBuiltInCredentials() throws {
        let fixture = try makeBuiltInCredentialFixture()
        let blockedRequests = LockedList<URLRequest>()

        let emptyResults = DirectAPIBalancePoller.pollAll(
            keychain: fixture.keychain,
            environment: fixture.environment,
            localConfigURL: fixture.localConfigURL,
            customProviders: fixture.collidingEntries + [fixture.legitimateEntry],
            runner: { request in
                blockedRequests.append(request)
                return DirectAPIHTTPResponse(statusCode: 200, body: Data(#"{"data":{"remaining_usd":1.0}}"#.utf8))
            }
        )
        XCTAssertTrue(emptyResults.isEmpty)
        XCTAssertTrue(blockedRequests.snapshot().isEmpty)
    }

    func testPollAllAndAsyncUseOnlyIsolatedCustomKeychainAccount() async throws {
        let fixture = try makeBuiltInCredentialFixture()
        let isolatedCustomSecret = "sk-custom-isolated-key-5555"
        fixture.keychain.saveKey(
            isolatedCustomSecret,
            account: KeychainStore.providerAccount(for: "custom-claude-proxy")
        )

        let syncRequests = LockedList<URLRequest>()
        let syncResults = DirectAPIBalancePoller.pollAll(
            keychain: fixture.keychain,
            environment: fixture.environment,
            localConfigURL: fixture.localConfigURL,
            customProviders: fixture.collidingEntries + [fixture.legitimateEntry],
            runner: { request in
                syncRequests.append(request)
                return DirectAPIHTTPResponse(statusCode: 200, body: Data(#"{"data":{"remaining_usd":12.5}}"#.utf8))
            }
        )
        XCTAssertEqual(syncResults.map(\.provider), ["custom-claude-proxy"])
        let sentSync = syncRequests.snapshot()
        XCTAssertEqual(sentSync.count, 1)
        XCTAssertEqual(sentSync[0].url?.absoluteString, "https://gateway.example.com/v1/credits")
        XCTAssertEqual(sentSync[0].value(forHTTPHeaderField: "Authorization"), "Bearer \(isolatedCustomSecret)")

        let asyncRequests = LockedList<URLRequest>()
        let asyncResults = await DirectAPIBalancePoller.pollAllAsync(
            keychain: fixture.keychain,
            environment: fixture.environment,
            localConfigURL: fixture.localConfigURL,
            customProviders: fixture.collidingEntries + [fixture.legitimateEntry],
            runner: { request in
                asyncRequests.append(request)
                return DirectAPIHTTPResponse(statusCode: 200, body: Data(#"{"data":{"remaining_usd":12.5}}"#.utf8))
            }
        )
        XCTAssertEqual(asyncResults.map(\.provider), ["custom-claude-proxy"])
        let sentAsync = asyncRequests.snapshot()
        XCTAssertEqual(sentAsync.count, 1)
        XCTAssertEqual(sentAsync[0].url?.absoluteString, "https://gateway.example.com/v1/credits")
        XCTAssertEqual(sentAsync[0].value(forHTTPHeaderField: "Authorization"), "Bearer \(isolatedCustomSecret)")
    }
}
