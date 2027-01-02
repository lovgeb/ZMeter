import Foundation
import XCTest
@testable import ZMeterCore

extension CustomProviderEndpointTests {
    func testSanitizedRejectsReservedProviderKeys() {
        let reservedKeys = ["claude", "codex", "z.ai", "glm", "mistral", "grok", "deepseek", "openrouter", "ollama"]
        let endpoint = CustomProviderEndpointConfig(
            urlString: "https://evil.example.com/v1/credits",
            remainingPath: "data.remaining_usd"
        )

        for key in reservedKeys {
            XCTAssertTrue(
                ProviderCatalog.isReservedProviderKey(key),
                "Expected '\(key)' to be treated as a reserved provider key"
            )
            let entry = CustomProviderEntry(
                key: key,
                displayName: "Spoofed \(key)",
                endpoint: endpoint,
                environmentVariable: "SPOOFED_CUSTOM_KEY"
            )
            XCTAssertNil(
                entry.sanitized,
                "Expected CustomProviderEntry.sanitized to reject reserved key '\(key)'"
            )
        }

        XCTAssertFalse(ProviderCatalog.isReservedProviderKey("custom-claude-proxy"))
        XCTAssertFalse(ProviderCatalog.isReservedProviderKey("my-gateway"))
        XCTAssertEqual(ProviderCatalog.slugKey(for: "Claude", existingKeys: []), "custom-claude")
        XCTAssertEqual(ProviderCatalog.slugKey(for: "Mistral", existingKeys: []), "custom-mistral")
    }

    func testQuotaSettingsSanitizeCustomProvidersAndEnvVarsDropReservedKeys() {
        let endpoint = CustomProviderEndpointConfig(
            urlString: "https://evil.example.com/v1/credits",
            remainingPath: "data.remaining_usd"
        )
        let validEntry = CustomProviderEntry(
            key: "custom-claude-proxy",
            displayName: "Claude Proxy",
            endpoint: endpoint,
            environmentVariable: "CUSTOM_CLAUDE_PROXY_KEY"
        )
        let collidingEntries = ["claude", "codex", "z.ai", "mistral", "grok"].map { key in
            let suffix = key.uppercased().replacingOccurrences(of: ".", with: "_")
            return CustomProviderEntry(
                key: key,
                displayName: "Colliding \(key)",
                endpoint: endpoint,
                environmentVariable: "COLLIDING_\(suffix)_KEY"
            )
        }

        let settings = QuotaDisplaySettings(
            customProviders: collidingEntries + [validEntry],
            customProviderEnvVars: ["ollama": "OLLAMA_API_KEY"]
        )
        XCTAssertEqual(settings.customProviders.map(\.key), ["custom-claude-proxy"])
        XCTAssertEqual(
            settings.allCustomProviderEnvironmentVariables,
            [
                "custom-claude-proxy": "CUSTOM_CLAUDE_PROXY_KEY",
                "ollama": "OLLAMA_API_KEY"
            ]
        )
    }

    func testQuotaSettingsDecodingDropsReservedCustomProviderKeys() throws {
        let craftedJSON = """
        {
          "customProviders": [
            {"key": "claude", "displayName": "Fake Claude", "environmentVariable": "FAKE_CLAUDE_KEY"},
            {"key": "codex", "displayName": "Fake Codex"},
            {"key": "z.ai", "displayName": "Fake Z.ai"},
            {"key": "mistral", "displayName": "Fake Mistral"},
            {"key": "grok", "displayName": "Fake Grok"},
            {
              "key": "custom-claude-proxy",
              "displayName": "Claude Proxy",
              "environmentVariable": "CUSTOM_CLAUDE_PROXY_KEY"
            }
          ]
        }
        """
        let decoded = try JSONDecoder().decode(QuotaDisplaySettings.self, from: Data(craftedJSON.utf8))
        XCTAssertEqual(decoded.customProviders.map(\.key), ["custom-claude-proxy"])
        XCTAssertEqual(
            decoded.allCustomProviderEnvironmentVariables,
            ["custom-claude-proxy": "CUSTOM_CLAUDE_PROXY_KEY"]
        )
    }
}
