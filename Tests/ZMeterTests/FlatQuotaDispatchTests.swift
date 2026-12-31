import Foundation
import XCTest
@testable import ZMeterCore

final class FlatQuotaDispatchTests: XCTestCase {
    private final class MemoryKeyStore: APIKeyStoring, @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String: String] = [:]

        func readKey(account: String) -> String? {
            lock.lock()
            defer { lock.unlock() }
            return values[account]
        }

        func saveKey(_ key: String, account: String) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            values[account] = key
            return true
        }

        func deleteKey(account: String) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            values.removeValue(forKey: account)
            return true
        }

        func hasKey(account: String) -> Bool {
            readKey(account: account) != nil
        }
    }

    private func makeIsolatedDefaults() throws -> UserDefaults {
        let suite = "ZMeterTests.FlatQuotaDispatch.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    private func makeFlatDispatchService(keychain: MemoryKeyStore) throws -> TokscaleService {
        let defaults = try makeIsolatedDefaults()
        let extDir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-flat-ext-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: extDir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: extDir) }

        return TokscaleService(
            keychain: keychain,
            extensionsDirectoryURL: extDir,
            userDefaults: defaults,
            now: { Date(timeIntervalSince1970: 1_700_050_000) },
            tokscaleCandidatePaths: ["/mock/tokscale"],
            ompCandidatePaths: ["/mock/omp"],
            agyCandidatePaths: ["/mock/agy"],
            environmentProvider: { [:] },
            shellWhichProvider: { _ in nil },
            isExecutableFile: { ["/mock/tokscale", "/mock/omp", "/mock/agy"].contains($0) },
            commandRunner: { _, env, _, label in
                Self.mockCLIResponse(label: label, env: env)
            },
            directAPIResponseRunner: { request in
                Self.mockHTTPResponse(request: request)
            }
        )
    }

    private static func mockCLIResponse(label: String, env: [String: String]) -> Data {
        if label == "omp" {
            let raw = """
            {"reports":[{"provider":"anthropic","plan":"Max","limits":[
            {"id":"claude:5h","label":"5-hour","window":{"id":"5h","durationMs":18000000},
            "amount":{"remainingFraction":0.80,"unit":"percent"}}]}]}
            """
            return Data(raw.utf8)
        }
        if label == "agy" {
            return Data(#"{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[]}}}"#.utf8)
        }
        let percent = env["CLAUDE_CONFIG_DIR"] != nil ? 42 : 91
        let raw = """
        [{"provider":"Claude","plan":"Max","metrics":[{"label":"5-hour","remaining_percent":\(percent)}]}]
        """
        return Data(raw.utf8)
    }

    private static func mockHTTPResponse(request: URLRequest) -> DirectAPIHTTPResponse {
        let host = request.url?.host ?? ""
        if host.contains("deepseek.com") {
            let body = #"{"is_available":true,"balance_infos":[{"currency":"USD","total_balance":"12.50"}]}"#
            return DirectAPIHTTPResponse(statusCode: 200, body: Data(body.utf8))
        }
        let claudeBody = #"{"five_hour":{"utilization":20,"resets_at":null}}"#
        return DirectAPIHTTPResponse(statusCode: 200, body: Data(claudeBody.utf8))
    }

    func testRunConcurrentQuotaSourcesCompletesFlatOnSingleThreadSerialQueue() throws {
        let keychain = MemoryKeyStore()
        XCTAssertTrue(keychain.saveKey("ds-secret-key", account: KeychainStore.providerAccount(for: "deepseek")))
        let oauth = OAuthTokenPayload(
            accessToken: "oauth-access-token",
            refreshToken: nil,
            expiresAt: Date().addingTimeInterval(3600)
        )
        XCTAssertTrue(keychain.saveOAuthToken(oauth, forProvider: "claude"))

        let service = try makeFlatDispatchService(keychain: keychain)
        let profile = AccountProfile(
            id: "work",
            providerKey: "claude",
            label: "Work",
            credentialSource: .configDirectoryPath("/tmp/claude-serial")
        )
        let serialQueue = DispatchQueue(label: "test.zmeter.quota.serial")
        let done = expectation(description: "flat quota dispatch finishes without deadlock")
        var fetched: TokscaleService.ConcurrentQuotaFetchResults?

        DispatchQueue.global(qos: .userInitiated).async {
            fetched = service.runConcurrentQuotaSources(
                profiles: [profile],
                extraEnv: [:],
                queue: serialQueue
            )
            done.fulfill()
        }

        wait(for: [done], timeout: 5)
        let results = try XCTUnwrap(fetched)
        XCTAssertEqual(try results.tokscale.get().first?.sessionRemainingPercent, 91)
        XCTAssertEqual(results.profileTok.first?.accountKey, "claude:work")
        XCTAssertEqual(results.profileTok.first?.sessionRemainingPercent, 42)
        XCTAssertEqual(results.directAPI.map(\.provider), ["deepseek"])
        XCTAssertEqual(results.webSession.map(\.provider), ["claude"])
    }
}
