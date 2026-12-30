import Foundation
import XCTest
@testable import ZMeterCore

extension DirectAPIBalancePollerTests {
    func testPollAllRespectsPriorityPausedProfilesAndMissingCredentials() throws {
        let keychain = DirectAPIMockKeychain()
        keychain.saveKey("ds-keychain-key", account: KeychainStore.providerAccount(for: "deepseek"))
        let seenAuth = LockedList<String>()

        let results = DirectAPIBalancePoller.pollAll(
            keychain: keychain,
            environment: [
                "DEEPSEEK_API_KEY": "ds-env-should-not-win",
                "OPENROUTER_API_KEY": "or-env-paused"
            ],
            localConfigURL: URL(filePath: "/tmp/nonexistent-zcode.json"),
            pausedProviderKeys: ["openrouter"],
            runner: { request in
                seenAuth.append(request.value(forHTTPHeaderField: "Authorization") ?? "")
                let json = """
                {"is_available":true,"balance_infos":[{"currency":"USD","total_balance":"5.00"}]}
                """
                return DirectAPIHTTPResponse(statusCode: 200, body: Data(json.utf8))
            }
        )

        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results[0].provider, "deepseek")
        XCTAssertEqual(seenAuth.snapshot(), ["Bearer ds-keychain-key"])
        let quotas = try results[0].result.get()
        XCTAssertEqual(quotas.first?.metrics.first?.remainingLabel, "$5.00")
    }

    func testTokscaleServiceTestProviderConnectionReturnsLiveQuotaAndPreservesLegacyRunner() {
        let keychain = DirectAPIMockKeychain()
        keychain.saveKey("sk-deepseek-live-0001", account: KeychainStore.providerAccount(for: "deepseek"))

        let directService = TokscaleService(
            keychain: keychain,
            localConfigURL: URL(filePath: "/tmp/nonexistent-zcode.json"),
            environmentProvider: { [:] },
            directAPIResponseRunner: { request in
                XCTAssertEqual(request.url?.absoluteString, "https://api.deepseek.com/user/balance")
                let json = """
                {"is_available":true,"balance_infos":[{"currency":"USD","total_balance":"19.75"}]}
                """
                return DirectAPIHTTPResponse(statusCode: 200, body: Data(json.utf8))
            }
        )

        let directExpectation = expectation(description: "directAPI connection test")
        directService.testProviderConnection(forProvider: "deepseek") { result in
            if case let .success(connection) = result {
                XCTAssertEqual(connection.status, .connectedWithQuota)
                XCTAssertEqual(connection.source, .keychain)
                XCTAssertEqual(connection.quotas.first?.metrics.first?.remainingLabel, "$19.75")
            } else {
                XCTFail("Expected connectedWithQuota, got \(result)")
            }
            directExpectation.fulfill()
        }

        let legacyService = TokscaleService(
            keychain: keychain,
            localConfigURL: URL(filePath: "/tmp/nonexistent-zcode.json"),
            environmentProvider: { [:] },
            connectionProbeRunner: { request in
                XCTAssertEqual(request.url?.absoluteString, "https://api.deepseek.com/user/balance")
                return 200
            }
        )

        let legacyExpectation = expectation(description: "legacy status-only probe")
        legacyService.testProviderConnection(forProvider: "deepseek") { result in
            if case let .success(connection) = result {
                XCTAssertEqual(connection.status, .connectedWithoutQuota)
                XCTAssertEqual(connection.source, .keychain)
                XCTAssertTrue(connection.quotas.isEmpty)
            } else {
                XCTFail("Expected connectedWithoutQuota for legacy runner, got \(result)")
            }
            legacyExpectation.fulfill()
        }

        wait(for: [directExpectation, legacyExpectation], timeout: 5)
    }
}
