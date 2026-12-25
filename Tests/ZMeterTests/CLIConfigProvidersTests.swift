import Foundation
import XCTest
@testable import ZMeterCore

private final class ConfigMockKeychain: APIKeyStoring {
    var keys: [String: String] = [:]
    var allowSave = true
    var allowDelete = true
    var saveCallCount = 0
    var deleteCallCount = 0

    func readKey(account: String) -> String? {
        keys[account]
    }

    @discardableResult
    func saveKey(_ value: String, account: String) -> Bool {
        saveCallCount += 1
        guard allowSave else { return false }
        keys[account] = value
        return true
    }

    @discardableResult
    func deleteKey(account: String) -> Bool {
        deleteCallCount += 1
        guard allowDelete else { return false }
        keys.removeValue(forKey: account)
        return true
    }
}

final class CLIConfigProvidersTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "CLIConfigProvidersTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func makeIsolatedDefaults() throws -> (suiteName: String, defaults: UserDefaults) {
        let suiteName = "com.zmeter.tests.config.providers.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suiteName)
        }
        return (suiteName, defaults)
    }

    private func makeService(
        defaults: UserDefaults,
        keychain: APIKeyStoring,
        binaries: Set<String> = ["/opt/homebrew/bin/tokscale"],
        environment: [String: String] = [:],
        localConfigURL: URL
    ) -> TokscaleService {
        TokscaleService(
            keychain: keychain,
            localConfigURL: localConfigURL,
            userDefaults: defaults,
            tokscaleCandidatePaths: ["/opt/homebrew/bin/tokscale"],
            ompCandidatePaths: ["/opt/homebrew/bin/omp"],
            agyCandidatePaths: ["/opt/homebrew/bin/agy"],
            environmentProvider: { environment },
            shellWhichProvider: { _ in nil },
            isExecutableFile: { binaries.contains($0) }
        )
    }

    func testOptionParsingForConfigProvidersAndValidate() throws {
        let list = try ZMeterCLIOptions.parse(["config", "providers", "list", "--format", "json"])
        XCTAssertEqual(list.command, .configProvidersList)
        XCTAssertEqual(list.format, .json)

        let enable = try ZMeterCLIOptions.parse(["config", "providers", "enable", "z.ai"])
        XCTAssertEqual(enable.command, .configProvidersEnable)
        XCTAssertEqual(enable.provider, "z.ai")

        let disable = try ZMeterCLIOptions.parse(["config", "providers", "disable", "claude"])
        XCTAssertEqual(disable.command, .configProvidersDisable)
        XCTAssertEqual(disable.provider, "claude")

        let setKey = try ZMeterCLIOptions.parse(["config", "providers", "set-key", "z.ai", "--stdin"])
        XCTAssertEqual(setKey.command, .configProvidersSetKey)
        XCTAssertEqual(setKey.provider, "z.ai")
        XCTAssertTrue(setKey.readFromStdin)

        let clearKey = try ZMeterCLIOptions.parse(["config", "providers", "clear-key", "z.ai"])
        XCTAssertEqual(clearKey.command, .configProvidersClearKey)
        XCTAssertEqual(clearKey.provider, "z.ai")

        let validate = try ZMeterCLIOptions.parse(["config", "validate", "--format=json"])
        XCTAssertEqual(validate.command, .configValidate)
        XCTAssertEqual(validate.format, .json)

        XCTAssertThrowsError(try ZMeterCLIOptions.parse(["config", "providers", "set-key", "z.ai"])) { error in
            XCTAssertEqual(error as? ZMeterCLIParseError, .missingRequiredOption("--stdin"))
        }
        let leakedArg = "sk-do-not-echo-this-key"
        XCTAssertThrowsError(
            try ZMeterCLIOptions.parse(["config", "providers", "set-key", "z.ai", leakedArg, "--stdin"])
        ) { error in
            XCTAssertFalse(error.localizedDescription.contains(leakedArg))
        }
        XCTAssertThrowsError(try ZMeterCLIOptions.parse(["config", "providers", "enable"])) { error in
            XCTAssertEqual(error as? ZMeterCLIParseError, .missingProvider("config providers enable"))
        }

        XCTAssertTrue(CLIFormatter.helpText.contains("diagnose"))
        XCTAssertTrue(CLIFormatter.helpText.contains("config providers list"))
        XCTAssertTrue(CLIFormatter.helpText.contains("config providers set-key"))
        XCTAssertTrue(CLIFormatter.helpText.contains("config validate"))
    }

    func testProvidersListReturnsAllNineBuiltInProvidersWithoutSecrets() throws {
        let dir = try makeTempDir()
        let (_, defaults) = try makeIsolatedDefaults()
        let keychain = ConfigMockKeychain()
        keychain.keys[KeychainStore.providerAccount(for: "claude")] = "sk-claude-keychain-secret"

        let localConfigURL = dir.appending(component: "zcode-config.json")
        try Data(#"{"model":{"main":{"apiKey":"zai-local-secret-1234"}}}"#.utf8).write(to: localConfigURL)

        var settings = QuotaDisplaySettings.default
        settings.hideProvider("kimi")
        QuotaDisplayPersistence.save(settings, to: defaults)

        let service = makeService(
            defaults: defaults,
            keychain: keychain,
            environment: ["OPENAI_API_KEY": "sk-openai-env-secret-5678"],
            localConfigURL: localConfigURL
        )
        let runner = ZMeterCLIRunner(
            cache: SnapshotCache(cacheURL: dir.appending(component: "snap.json")),
            defaults: defaults,
            dependencies: CLIRuntimeDependencies(tokscaleService: service)
        )

        let output = try runner.execute(ZMeterCLIOptions.parse(["config", "providers", "list", "--format", "json"]))
        XCTAssertEqual(output.exitCode, 0)
        XCTAssertFalse(output.stdout.contains("sk-claude-keychain-secret"))
        XCTAssertFalse(output.stdout.contains("sk-openai-env-secret-5678"))
        XCTAssertFalse(output.stdout.contains("zai-local-secret-1234"))

        let payload = try JSONDecoder().decode(CLIProvidersListPayload.self, from: Data(output.stdout.utf8))
        XCTAssertEqual(payload.providers.count, 9)
        XCTAssertEqual(
            payload.providers.map(\.key),
            ProviderCredentialRegistry.builtInProviders.map(\.canonicalKey)
        )

        let zai = try XCTUnwrap(payload.providers.first { $0.key == "z.ai" })
        XCTAssertEqual(zai.credentialSource, "localConfig")
        XCTAssertFalse(zai.hasKeychainKey)
        XCTAssertEqual(zai.environmentVariables, ["GLM_API_KEY", "ZAI_API_KEY"])

        let claude = try XCTUnwrap(payload.providers.first { $0.key == "claude" })
        XCTAssertEqual(claude.credentialSource, "keychain")
        XCTAssertTrue(claude.hasKeychainKey)

        let codex = try XCTUnwrap(payload.providers.first { $0.key == "codex" })
        XCTAssertEqual(codex.credentialSource, "environment")

        let kimi = try XCTUnwrap(payload.providers.first { $0.key == "kimi" })
        XCTAssertTrue(kimi.hidden)
        XCTAssertFalse(kimi.enabled)
        XCTAssertEqual(kimi.credentialSource, "none")
    }

    func testProvidersDisableAndEnableNormalizesAliasAndPersists() throws {
        let dir = try makeTempDir()
        let (_, defaults) = try makeIsolatedDefaults()
        let keychain = ConfigMockKeychain()
        let service = makeService(
            defaults: defaults,
            keychain: keychain,
            localConfigURL: dir.appending(component: "missing.json")
        )
        let runner = ZMeterCLIRunner(
            cache: SnapshotCache(cacheURL: dir.appending(component: "snap.json")),
            defaults: defaults,
            dependencies: CLIRuntimeDependencies(tokscaleService: service)
        )

        let disableOut = try runner.execute(
            ZMeterCLIOptions.parse(["config", "providers", "disable", "glm", "--format", "json"])
        )
        XCTAssertEqual(disableOut.exitCode, 0)
        let disablePayload = try JSONDecoder().decode(
            CLIProviderMutationPayload.self,
            from: Data(disableOut.stdout.utf8)
        )
        XCTAssertEqual(disablePayload.provider, "z.ai")
        XCTAssertTrue(disablePayload.hidden)
        XCTAssertTrue(QuotaDisplayPersistence.load(from: defaults).isProviderHidden("z.ai"))

        let enableOut = try runner.execute(
            ZMeterCLIOptions.parse(["config", "providers", "enable", "z.ai", "--format", "json"])
        )
        XCTAssertEqual(enableOut.exitCode, 0)
        XCTAssertFalse(QuotaDisplayPersistence.load(from: defaults).isProviderHidden("z.ai"))

        let unknownOut = try runner.execute(
            ZMeterCLIOptions.parse(["config", "providers", "disable", "nonexistent-provider"])
        )
        XCTAssertEqual(unknownOut.exitCode, 1)
        XCTAssertTrue(unknownOut.stderr.contains("Unknown provider"))
    }

    func testSetKeyFromStdinClearKeyAndKeychainFailureRemediation() throws {
        let dir = try makeTempDir()
        let (_, defaults) = try makeIsolatedDefaults()
        let keychain = ConfigMockKeychain()
        let service = makeService(
            defaults: defaults,
            keychain: keychain,
            localConfigURL: dir.appending(component: "missing.json")
        )
        let secret = "sk-test-trimmed-key-7777"
        let runner = ZMeterCLIRunner(
            cache: SnapshotCache(cacheURL: dir.appending(component: "snap.json")),
            defaults: defaults,
            dependencies: CLIRuntimeDependencies(
                tokscaleService: service,
                readStdin: { "  \(secret)\n" }
            )
        )

        let setOut = try runner.execute(
            ZMeterCLIOptions.parse(["config", "providers", "set-key", "glm", "--stdin", "--format", "json"])
        )
        XCTAssertEqual(setOut.exitCode, 0)
        XCTAssertFalse(setOut.stdout.contains(secret))
        XCTAssertEqual(keychain.keys[KeychainStore.glmAccount], secret)

        let emptyRunner = ZMeterCLIRunner(
            cache: SnapshotCache(cacheURL: dir.appending(component: "snap.json")),
            defaults: defaults,
            dependencies: CLIRuntimeDependencies(tokscaleService: service, readStdin: { "   \n" })
        )
        let emptyOut = try emptyRunner.execute(
            ZMeterCLIOptions.parse(["config", "providers", "set-key", "z.ai", "--stdin"])
        )
        XCTAssertEqual(emptyOut.exitCode, 1)
        XCTAssertTrue(emptyOut.stderr.contains("empty"))
        XCTAssertEqual(keychain.keys[KeychainStore.glmAccount], secret)

        keychain.allowSave = false
        let lockedOut = try runner.execute(
            ZMeterCLIOptions.parse(["config", "providers", "set-key", "z.ai", "--stdin"])
        )
        XCTAssertEqual(lockedOut.exitCode, 1)
        XCTAssertTrue(lockedOut.stderr.contains("security unlock-keychain"))
        XCTAssertFalse(lockedOut.stderr.contains(secret))
        XCTAssertEqual(keychain.keys[KeychainStore.glmAccount], secret)

        keychain.allowSave = true
        let clearOut = try runner.execute(
            ZMeterCLIOptions.parse(["config", "providers", "clear-key", "z.ai", "--format", "json"])
        )
        XCTAssertEqual(clearOut.exitCode, 0)
        XCTAssertNil(keychain.keys[KeychainStore.glmAccount])
    }

    func testConfigValidateDetectsErrorsAndNeverMutatesDefaultsOrKeychain() throws {
        let dir = try makeTempDir()
        let (_, defaults) = try makeIsolatedDefaults()
        let keychain = ConfigMockKeychain()
        let service = makeService(
            defaults: defaults,
            keychain: keychain,
            binaries: ["/opt/homebrew/bin/tokscale"],
            localConfigURL: dir.appending(component: "missing.json")
        )
        let runner = ZMeterCLIRunner(
            cache: SnapshotCache(cacheURL: dir.appending(component: "snap.json")),
            defaults: defaults,
            dependencies: CLIRuntimeDependencies(tokscaleService: service)
        )

        let okOut = try runner.execute(ZMeterCLIOptions.parse(["config", "validate", "--format", "json"]))
        XCTAssertEqual(okOut.exitCode, 0)
        let okPayload = try JSONDecoder().decode(CLIConfigValidatePayload.self, from: Data(okOut.stdout.utf8))
        XCTAssertTrue(okPayload.valid)
        XCTAssertNil(defaults.string(forKey: TokscaleService.CLITool.tokscale.defaultsKey))
        XCTAssertEqual(keychain.saveCallCount, 0)
        XCTAssertEqual(keychain.deleteCallCount, 0)

        defaults.set(Data("{not-json".utf8), forKey: QuotaDisplayPersistence.defaultsKey)
        defaults.set(Data("{bad-subs".utf8), forKey: SubscriptionPersistence.defaultsKey)
        let badOut = try runner.execute(ZMeterCLIOptions.parse(["config", "validate", "--format", "json"]))
        XCTAssertEqual(badOut.exitCode, 1)
        let badPayload = try JSONDecoder().decode(CLIConfigValidatePayload.self, from: Data(badOut.stdout.utf8))
        XCTAssertFalse(badPayload.valid)
        XCTAssertEqual(badPayload.checks.first { $0.name == "quotaDisplaySettings" }?.status, "error")
        XCTAssertEqual(badPayload.checks.first { $0.name == "subscriptions" }?.status, "error")
    }
}
