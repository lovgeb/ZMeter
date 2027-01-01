import Foundation
import XCTest
@testable import ZMeterCore

private final class EnvMappingMockKeychain: APIKeyStoring {
    private let lock = NSLock()
    private var storage: [String: String] = [:]

    func readKey(account: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return storage[account]
    }

    @discardableResult
    func saveKey(_ value: String, account: String) -> Bool {
        lock.lock()
        storage[account] = value
        lock.unlock()
        return true
    }

    @discardableResult
    func deleteKey(account: String) -> Bool {
        lock.lock()
        storage.removeValue(forKey: account)
        lock.unlock()
        return true
    }
}

final class ProviderEnvVarMappingTests: XCTestCase {
    // MARK: - Env Var Validation

    func testValidatorAcceptsValidSyntax() {
        XCTAssertEqual(
            ProviderEnvironmentVariableValidator.validate("MY_GATEWAY_API_KEY", forProvider: "my-gateway"),
            .success("MY_GATEWAY_API_KEY")
        )
        XCTAssertEqual(
            ProviderEnvironmentVariableValidator.validate("  OLLAMA_API_KEY  ", forProvider: "ollama"),
            .success("OLLAMA_API_KEY")
        )
        XCTAssertEqual(ProviderEnvironmentVariableValidator.validate("A", forProvider: "my-gateway"), .success("A"))
        XCTAssertEqual(
            ProviderEnvironmentVariableValidator.validate("A1_B2_C3", forProvider: "my-gateway"),
            .success("A1_B2_C3")
        )
    }

    func testValidatorRejectsInvalidSyntax() {
        let invalidInputs = [
            "",
            "   ",
            "my_gateway_key",
            "1_LEADING_DIGIT",
            "MY-GATEWAY-KEY",
            "MY GATEWAY KEY",
            "MY$KEY",
            "_LEADING_UNDERSCORE"
        ]
        for input in invalidInputs {
            XCTAssertEqual(
                ProviderEnvironmentVariableValidator.validate(input, forProvider: "my-gateway"),
                .failure(.invalidFormat),
                "Expected invalidFormat for \(input)"
            )
        }
    }

    func testValidatorRejectsReservedSystemVariables() {
        let reserved = [
            "PATH",
            "HOME",
            "SHELL",
            "USER",
            "TMPDIR",
            "DYLD_INSERT_LIBRARIES",
            "DYLD_LIBRARY_PATH",
            "LD_PRELOAD",
            "LD_LIBRARY_PATH"
        ]
        for name in reserved {
            XCTAssertEqual(
                ProviderEnvironmentVariableValidator.validate(name, forProvider: "my-gateway"),
                .failure(.reservedSystemVariable(name)),
                "Expected reservedSystemVariable for \(name)"
            )
        }
    }

    func testValidatorRejectsBuiltInAndExtraMappedConflicts() {
        let builtInCases: [(String, String)] = [
            ("ANTHROPIC_API_KEY", "claude"),
            ("OPENAI_API_KEY", "codex"),
            ("ZAI_API_KEY", "z.ai"),
            ("DEEPSEEK_API_KEY", "deepseek"),
            ("OPENROUTER_API_KEY", "openrouter"),
            ("MISTRAL_API_KEY", "mistral"),
            ("DOUBAO_API_KEY", "doubao")
        ]
        for (envVar, expectedProvider) in builtInCases {
            XCTAssertEqual(
                ProviderEnvironmentVariableValidator.validate(envVar, forProvider: "my-gateway"),
                .failure(.conflictsWithBuiltInProvider(variable: envVar, providerKey: expectedProvider)),
                "Expected built-in conflict for \(envVar)"
            )
        }
    }

    func testValidatorRejectsDuplicateCustomProviderEnvVarsButAllowsSelf() {
        let existingBindings = [
            "my-gateway": "MY_GATEWAY_API_KEY",
            "ollama": "OLLAMA_API_KEY"
        ]

        XCTAssertEqual(
            ProviderEnvironmentVariableValidator.validate(
                "MY_GATEWAY_API_KEY",
                forProvider: "my-gateway",
                existingCustomBindings: existingBindings
            ),
            .success("MY_GATEWAY_API_KEY")
        )

        XCTAssertEqual(
            ProviderEnvironmentVariableValidator.validate(
                "MY_GATEWAY_API_KEY",
                forProvider: "other-proxy",
                existingCustomBindings: existingBindings
            ),
            .failure(.conflictsWithCustomProvider(variable: "MY_GATEWAY_API_KEY", providerKey: "my-gateway"))
        )

        XCTAssertEqual(
            ProviderEnvironmentVariableValidator.validate(
                "OLLAMA_API_KEY",
                forProvider: "other-proxy",
                existingCustomBindings: existingBindings
            ),
            .failure(.conflictsWithCustomProvider(variable: "OLLAMA_API_KEY", providerKey: "ollama"))
        )
    }

    // MARK: - Codable & Settings Persistence

    func testCustomProviderEntryBackwardCompatibleDecodeAndRoundTrip() throws {
        let legacyJSON = #"{"key":"my-gateway","displayName":"My Gateway"}"#
        let legacyDecoded = try JSONDecoder().decode(CustomProviderEntry.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(legacyDecoded.key, "my-gateway")
        XCTAssertNil(legacyDecoded.endpoint)
        XCTAssertNil(legacyDecoded.environmentVariable)

        let endpoint = CustomProviderEndpointConfig(
            urlString: "https://gateway.example.com/v1/credits",
            remainingPath: "data.remaining_usd"
        )
        let full = CustomProviderEntry(
            key: "my-gateway",
            displayName: "My Gateway",
            endpoint: endpoint,
            environmentVariable: "MY_GATEWAY_API_KEY"
        )
        let data = try JSONEncoder().encode(full)
        let roundTripped = try JSONDecoder().decode(CustomProviderEntry.self, from: data)
        XCTAssertEqual(roundTripped, full)
        XCTAssertEqual(roundTripped.environmentVariable, "MY_GATEWAY_API_KEY")
        XCTAssertEqual(roundTripped.endpoint, endpoint)

        let badEnvJSON = #"{"key":"my-gateway","displayName":"My Gateway","environmentVariable":"PATH"}"#
        let badDecoded = try JSONDecoder().decode(CustomProviderEntry.self, from: Data(badEnvJSON.utf8))
        XCTAssertNil(badDecoded.environmentVariable)
    }

    func testQuotaDisplaySettingsCustomProviderEnvVarsRoundTripAndPreview() throws {
        let legacyJSON = #"{"hiddenMetrics":[]}"#
        let legacySettings = try JSONDecoder().decode(QuotaDisplaySettings.self, from: Data(legacyJSON.utf8))
        XCTAssertTrue(legacySettings.customProviderEnvVars.isEmpty)

        var settings = QuotaDisplaySettings()
        settings.addProviderKey("ollama")
        XCTAssertEqual(
            settings.updateCustomEnvironmentVariable("OLLAMA_API_KEY", forProvider: "ollama"),
            .success("OLLAMA_API_KEY")
        )
        let custom = try XCTUnwrap(settings.addCustomProvider(displayName: "My Gateway"))
        XCTAssertEqual(
            settings.updateCustomEnvironmentVariable("MY_GATEWAY_API_KEY", forProvider: custom.key),
            .success("MY_GATEWAY_API_KEY")
        )

        XCTAssertEqual(settings.customEnvironmentVariable(forProvider: "ollama"), "OLLAMA_API_KEY")
        XCTAssertEqual(settings.customEnvironmentVariable(forProvider: custom.key), "MY_GATEWAY_API_KEY")

        let encoded = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(QuotaDisplaySettings.self, from: encoded)
        XCTAssertEqual(decoded.customProviderEnvVars["ollama"], "OLLAMA_API_KEY")
        XCTAssertEqual(
            decoded.customProviders.first(where: { $0.key == custom.key })?.environmentVariable,
            "MY_GATEWAY_API_KEY"
        )

        let preview = PortablePreferencesImportPreview.build(
            currentQuotaSettings: QuotaDisplaySettings(),
            importedQuotaSettings: decoded,
            currentSubscriptionRecords: [],
            importedSubscriptionRecords: [],
            currentLanguage: .english,
            importedLanguage: .english,
            currentCurrency: .usd,
            importedCurrency: .usd
        )
        XCTAssertGreaterThan(preview.changedSettingsCount, 0)

        settings.removeAddedProviderKey("ollama")
        XCTAssertNil(settings.customProviderEnvVars["ollama"])
    }

    // MARK: - Runtime Env Injection & Secret Redaction

    func testResolvedTokscaleEnvironmentInjectsCustomAndUnmappedSecretsAndRedactsLogs() {
        let keychain = EnvMappingMockKeychain()
        let customSecret = "sk-custom-gateway-secret-998877"
        let ollamaSecret = "sk-ollama-local-secret-445566"
        let builtInSecret = "sk-ant-built-in-secret-112233"

        keychain.saveKey(customSecret, account: KeychainStore.providerAccount(for: "my-gateway"))
        keychain.saveKey(ollamaSecret, account: KeychainStore.providerAccount(for: "ollama"))
        keychain.saveKey(builtInSecret, account: KeychainStore.providerAccount(for: "claude"))
        keychain.saveKey("should-not-inject-path", account: KeychainStore.providerAccount(for: "bad-reserved"))
        keychain.saveKey("should-not-override-claude", account: KeychainStore.providerAccount(for: "bad-conflict"))

        let customProviders = [
            CustomProviderEntry(
                key: "my-gateway",
                displayName: "My Gateway",
                environmentVariable: "MY_GATEWAY_API_KEY"
            ),
            CustomProviderEntry(key: "bad-reserved", displayName: "Bad Reserved", environmentVariable: "PATH"),
            CustomProviderEntry(
                key: "bad-conflict",
                displayName: "Bad Conflict",
                environmentVariable: "ANTHROPIC_API_KEY"
            )
        ]
        let mergedEnvVars = TokscaleService.mergedCustomProviderEnvVars(
            customProviders: customProviders,
            customProviderEnvVars: ["ollama": "OLLAMA_API_KEY", "cline": "invalid-env-name"]
        )
        let missingConfig = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-missing-\(UUID().uuidString).json")
        let resolved = ProviderCredentialRegistry.resolvedTokscaleEnvironment(
            keychain: keychain,
            environment: ["PATH": "/usr/bin:/bin"],
            localConfigURL: missingConfig,
            customProviderEnvVars: mergedEnvVars
        )

        XCTAssertEqual(resolved["MY_GATEWAY_API_KEY"], customSecret)
        XCTAssertEqual(resolved["OLLAMA_API_KEY"], ollamaSecret)
        XCTAssertEqual(resolved["ANTHROPIC_API_KEY"], builtInSecret)
        XCTAssertNil(resolved["PATH"])
        XCTAssertNil(resolved["invalid-env-name"])
        XCTAssertFalse(ZMeterLogger.redact("leaked=\(customSecret)").contains(customSecret))
        XCTAssertFalse(ZMeterLogger.redact("leaked=\(ollamaSecret)").contains(ollamaSecret))
    }
}
