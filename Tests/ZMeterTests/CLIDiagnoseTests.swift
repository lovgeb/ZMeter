import Foundation
import XCTest
@testable import ZMeterCore

private final class DiagnoseMockKeychain: APIKeyStoring {
    var keys: [String: String] = [:]

    func readKey(account: String) -> String? {
        keys[account]
    }

    @discardableResult
    func saveKey(_ value: String, account: String) -> Bool {
        keys[account] = value
        return true
    }

    @discardableResult
    func deleteKey(account: String) -> Bool {
        keys.removeValue(forKey: account)
        return true
    }
}

final class CLIDiagnoseTests: XCTestCase {
    private let anchorDate = Date(timeIntervalSince1970: 1_760_000_000)

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "CLIDiagnoseTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func makeIsolatedDefaults() throws -> (suiteName: String, defaults: UserDefaults) {
        let suiteName = "com.zmeter.tests.diagnose.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suiteName)
        }
        return (suiteName, defaults)
    }

    private func makeService(
        defaults: UserDefaults,
        keychain: APIKeyStoring,
        binaries: Set<String>,
        environment: [String: String] = [:],
        localConfigURL: URL
    ) -> TokscaleService {
        TokscaleService(
            keychain: keychain,
            localConfigURL: localConfigURL,
            userDefaults: defaults,
            tokscaleCandidatePaths: ["/opt/homebrew/bin/tokscale"],
            ompCandidatePaths: ["/Users/alice/.local/bin/omp"],
            agyCandidatePaths: ["/usr/local/bin/agy"],
            environmentProvider: { environment },
            shellWhichProvider: { _ in nil },
            isExecutableFile: { binaries.contains($0) }
        )
    }

    func testDiagnoseOptionParsing() throws {
        let basic = try ZMeterCLIOptions.parse(["diagnose"])
        XCTAssertEqual(basic.command, .diagnose)
        XCTAssertEqual(basic.format, .text)
        XCTAssertFalse(basic.noFetch)
        XCTAssertNil(basic.provider)
        XCTAssertNil(basic.outputURL)

        let full = try ZMeterCLIOptions.parse([
            "diagnose",
            "--format", "json",
            "--provider", "claude",
            "--no-fetch",
            "--output=/tmp/zmeter-diag.json",
            "--defaults-domain", "com.example.zmeter"
        ])
        XCTAssertEqual(full.command, .diagnose)
        XCTAssertEqual(full.format, .json)
        XCTAssertEqual(full.provider, "claude")
        XCTAssertTrue(full.noFetch)
        XCTAssertEqual(full.outputURL?.path(percentEncoded: false), "/tmp/zmeter-diag.json")
        XCTAssertEqual(full.defaultsDomain, "com.example.zmeter")

        XCTAssertEqual(try ZMeterCLIOptions.parse(["diagnose", "--help"]).command, .help)
        XCTAssertThrowsError(try ZMeterCLIOptions.parse(["diagnose", "--fresh"]))
        XCTAssertThrowsError(try ZMeterCLIOptions.parse(["diagnose", "--format", "yaml"]))
    }

    func testDiagnoseJSONHealthyAndSchemaStability() throws {
        let dir = try makeTempDir()
        let (_, defaults) = try makeIsolatedDefaults()
        let runner = makeHealthyDiagnoseRunner(dir: dir, defaults: defaults)

        let output = try runner.execute(ZMeterCLIOptions.parse(["diagnose", "--format", "json"]))
        XCTAssertEqual(output.exitCode, 0)
        XCTAssertTrue(output.stderr.isEmpty)
        XCTAssertFalse(output.stdout.contains("sk-live-secret-zai-9999"))
        XCTAssertFalse(output.stdout.contains("sk-ant-env-secret-8888"))
        XCTAssertFalse(output.stdout.contains("/Users/alice"))

        let payload = try SnapshotCache.makeDecoder().decode(
            CLIDiagnosePayload.self,
            from: Data(output.stdout.utf8)
        )
        try assertHealthyDiagnosePayload(payload)
    }

    func testDiagnoseNoFetchSkipsLiveQuotaRequests() throws {
        let dir = try makeTempDir()
        let (_, defaults) = try makeIsolatedDefaults()
        let keychain = DiagnoseMockKeychain()
        let service = makeService(
            defaults: defaults,
            keychain: keychain,
            binaries: ["/opt/homebrew/bin/tokscale"],
            localConfigURL: dir.appending(component: "missing-zcode.json")
        )
        var fetchCalled = false
        let date = anchorDate
        let runner = ZMeterCLIRunner(
            cache: SnapshotCache(cacheURL: dir.appending(component: "snap.json")),
            defaults: defaults,
            now: { date },
            dependencies: CLIRuntimeDependencies(
                tokscaleService: service,
                fetchQuotaDiagnostics: { _, _ in
                    fetchCalled = true
                    return .failure(TokscaleError.binaryNotFound)
                },
                logger: ZMeterLogger(logURL: dir.appending(component: "zmeter.log"))
            )
        )

        let output = try runner.execute(ZMeterCLIOptions.parse(["diagnose", "--no-fetch", "--format", "json"]))
        XCTAssertEqual(output.exitCode, 0)
        XCTAssertFalse(fetchCalled)

        let payload = try SnapshotCache.makeDecoder().decode(
            CLIDiagnosePayload.self,
            from: Data(output.stdout.utf8)
        )
        XCTAssertTrue(payload.fetchSkipped)
        XCTAssertTrue(payload.sourceHealth.isEmpty)
        XCTAssertTrue(payload.providers.allSatisfy { $0.quotaDetected == nil })
    }

    func testDiagnoseProviderFilterAndOutputRedactionOnFailure() throws {
        let dir = try makeTempDir()
        let (_, defaults) = try makeIsolatedDefaults()
        let injectedSecret = "sk-injected-secret-token-4242"
        let runner = makeFailingDiagnoseRunner(dir: dir, defaults: defaults, secret: injectedSecret)

        let outFile = dir.appending(path: "reports/diag.json")
        let output = try runner.execute(ZMeterCLIOptions.parse([
            "diagnose",
            "--provider", "anthropic",
            "--output", outFile.path(percentEncoded: false)
        ]))
        XCTAssertEqual(output.exitCode, 1)
        XCTAssertTrue(output.stdout.contains("Wrote redacted diagnostic report to"))
        XCTAssertFalse(output.stdout.contains(injectedSecret))

        let fileContent = try String(contentsOf: outFile, encoding: .utf8)
        XCTAssertFalse(fileContent.contains(injectedSecret))
        XCTAssertFalse(fileContent.contains("/Users/bob"))
        XCTAssertTrue(fileContent.contains("[REDACTED]"))

        let payload = try SnapshotCache.makeDecoder().decode(
            CLIDiagnosePayload.self,
            from: Data(fileContent.utf8)
        )
        XCTAssertFalse(payload.healthy)
        XCTAssertEqual(payload.providerFilter, "claude")
        XCTAssertEqual(payload.providers.map(\.key), ["claude"])
        XCTAssertEqual(payload.sourceHealth.first?.errorCategory, .authExpired)
        XCTAssertFalse(payload.nextSteps.isEmpty)
    }

    private func makeHealthyDiagnoseRunner(dir: URL, defaults: UserDefaults) -> ZMeterCLIRunner {
        let keychain = DiagnoseMockKeychain()
        keychain.keys[KeychainStore.glmAccount] = "sk-live-secret-zai-9999"

        var settings = QuotaDisplaySettings.default
        settings.hideProvider("cursor")
        QuotaDisplayPersistence.save(settings, to: defaults)

        let service = makeService(
            defaults: defaults,
            keychain: keychain,
            binaries: ["/opt/homebrew/bin/tokscale", "/Users/alice/.local/bin/omp"],
            environment: ["ANTHROPIC_API_KEY": "sk-ant-env-secret-8888"],
            localConfigURL: dir.appending(component: "missing-zcode.json")
        )
        let logger = ZMeterLogger(logURL: dir.appending(component: "zmeter.log"), homePath: "/Users/alice")
        let claudeQuota = ProviderQuota(
            provider: "Claude",
            canonicalKey: "claude",
            plan: "Max",
            sessionRemainingPercent: 75,
            sessionResetsAt: nil,
            weeklyRemainingPercent: 60,
            weeklyResetsAt: nil,
            metrics: []
        )
        let date = anchorDate
        return ZMeterCLIRunner(
            cache: SnapshotCache(cacheURL: dir.appending(component: "snap.json")),
            defaults: defaults,
            now: { date },
            dependencies: CLIRuntimeDependencies(
                tokscaleService: service,
                fetchQuotaDiagnostics: { _, _ in
                    .success(QuotaFetchResult(
                        quotas: [claudeQuota],
                        unavailableProviders: [],
                        sourceHealth: [
                            .healthy(source: .tokscale, at: date),
                            .healthy(source: .omp, at: date),
                            .notInstalled(source: .agy, at: date)
                        ]
                    ))
                },
                logger: logger
            )
        )
    }

    private func assertHealthyDiagnosePayload(_ payload: CLIDiagnosePayload) throws {
        XCTAssertEqual(payload.schemaVersion, 1)
        XCTAssertTrue(payload.healthy)
        XCTAssertFalse(payload.fetchSkipped)
        XCTAssertEqual(payload.binaries.map(\.name), ["tokscale", "omp", "agy"])
        XCTAssertEqual(payload.binaries.map(\.installed), [true, true, false])
        XCTAssertEqual(payload.providers.count, ProviderCredentialRegistry.builtInProviders.count)
        XCTAssertEqual(payload.sourceHealth.count, 3)

        let zai = try XCTUnwrap(payload.providers.first { $0.key == "z.ai" })
        XCTAssertEqual(zai.credentialSource, "keychain")
        XCTAssertTrue(zai.hasKeychainKey)
        XCTAssertTrue(zai.enabled)

        let claude = try XCTUnwrap(payload.providers.first { $0.key == "claude" })
        XCTAssertEqual(claude.credentialSource, "environment")
        XCTAssertEqual(claude.quotaDetected, true)

        let cursor = try XCTUnwrap(payload.providers.first { $0.key == "cursor" })
        XCTAssertTrue(cursor.hidden)
        XCTAssertFalse(cursor.enabled)
    }

    private func makeFailingDiagnoseRunner(
        dir: URL,
        defaults: UserDefaults,
        secret: String
    ) -> ZMeterCLIRunner {
        let keychain = DiagnoseMockKeychain()
        keychain.keys[KeychainStore.providerAccount(for: "claude")] = secret
        let service = makeService(
            defaults: defaults,
            keychain: keychain,
            binaries: ["/opt/homebrew/bin/tokscale"],
            localConfigURL: dir.appending(component: "missing-zcode.json")
        )
        let authError = TokscaleError.executionFailed(
            exitCode: 1,
            message: "401 Unauthorized for /Users/bob/.config using Bearer \(secret)"
        )
        let date = anchorDate
        return ZMeterCLIRunner(
            cache: SnapshotCache(cacheURL: dir.appending(component: "snap.json")),
            defaults: defaults,
            now: { date },
            dependencies: CLIRuntimeDependencies(
                tokscaleService: service,
                fetchQuotaDiagnostics: { _, _ in
                    .failure(QuotaFetchFailure(
                        underlying: authError,
                        sourceHealth: [.failed(source: .tokscale, error: authError, at: date)]
                    ))
                },
                logger: ZMeterLogger(logURL: dir.appending(component: "zmeter.log"))
            )
        )
    }
}
