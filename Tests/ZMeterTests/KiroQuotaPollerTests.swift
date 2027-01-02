import Foundation
import SQLite3
import XCTest
@testable import ZMeterCore
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

final class KiroQuotaPollerTests: XCTestCase {
    override func tearDown() {
        KiroLocalTokenReader.invalidateCache()
        super.tearDown()
    }

    func testKiroCatalogAndRuntimeCapabilityAreLiveQuota() {
        let entry = ProviderCatalog.entry(for: "kiro")
        XCTAssertNotNil(entry)
        XCTAssertTrue(entry?.isBuiltInCredentialProvider == true)
        XCTAssertEqual(entry?.displayName(chinese: false), "Kiro")
        XCTAssertEqual(
            ProviderCredentialRegistry.runtimeCapability(for: "kiro"),
            .liveQuota(envVars: ["KIRO_API_KEY"])
        )
        XCTAssertEqual(
            ProviderCredentialRegistry.runtimeCapability(for: "kiro").badgeLabel(source: .localConfig, chinese: false),
            "Live Quota + Local Config"
        )
        XCTAssertTrue(DirectAPIBalancePoller.supports(providerKey: "kiro"))
        XCTAssertNotNil(ProviderConnectionProbe.endpoint(for: "kiro"))
    }

    func testKiroLocalTokenReaderReadsSQLiteAndHandlesMissingOrUnreadable() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let missingDB = dir.appending(component: "missing-kiro.sqlite3")
        XCTAssertEqual(KiroLocalTokenReader.readAccessTokenResult(at: missingDB), .missing)
        XCTAssertNil(KiroLocalTokenReader.readAccessToken(at: missingDB))

        let token = "kiro_odic_secret_token_987654"
        let validDB = dir.appending(component: "valid-kiro.sqlite3")
        try writeKiroAuthDB(
            at: validDB,
            rows: ["kirocli:odic:token": "{\"access_token\":\"\(token)\",\"region\":\"us-east-1\"}"]
        )
        XCTAssertEqual(KiroLocalTokenReader.readAccessTokenResult(at: validDB), .token(token))
        XCTAssertEqual(KiroLocalTokenReader.readAccessToken(at: validDB), token)
        XCTAssertFalse(ZMeterLogger.redact("Authorization: Bearer \(token)").contains(token))

        let corruptDB = dir.appending(component: "corrupt-kiro.sqlite3")
        try Data("not a sqlite database".utf8).write(to: corruptDB)
        XCTAssertEqual(KiroLocalTokenReader.readAccessTokenResult(at: corruptDB), .unreadable)
        XCTAssertNil(KiroLocalTokenReader.readAccessToken(at: corruptDB))

        let badJSONDB = dir.appending(component: "bad-json-kiro.sqlite3")
        try writeKiroAuthDB(at: badJSONDB, rows: ["kirocli:social:token": "{not-valid-json"])
        XCTAssertEqual(KiroLocalTokenReader.readAccessTokenResult(at: badJSONDB), .unreadable)
    }

    func testKiroGetUsageLimitsParsingMonthlyBonusAndOverage() throws {
        let now = try XCTUnwrap(QuotaParser.parseDate("2026-04-20T00:00:00Z"))
        let resetEpoch: Double = 1_777_593_600
        let bonusExpiryEpoch: Double = 1_778_803_200
        let json = Self.kiroProUsageLimitsJSON(resetEpoch: resetEpoch, bonusExpiryEpoch: bonusExpiryEpoch)

        let quota = try DirectAPIBalancePoller.parseKiroQuota(data: Data(json.utf8), now: now)
        XCTAssertEqual(quota.canonicalKey, "kiro")
        XCTAssertEqual(quota.provider, "Kiro")
        XCTAssertEqual(quota.plan, "Pro")
        XCTAssertEqual(quota.metrics.count, 3)

        XCTAssertEqual(quota.metrics[0].label, "Monthly")
        XCTAssertEqual(quota.metrics[0].remainingPercent ?? 0, 74.0, accuracy: 0.01)
        XCTAssertEqual(quota.metrics[0].remainingLabel, "370 / 500 credits")
        XCTAssertEqual(quota.metrics[0].resetsAt, Date(timeIntervalSince1970: resetEpoch))

        XCTAssertEqual(quota.metrics[1].label, "Bonus")
        XCTAssertNil(quota.metrics[1].remainingPercent)
        XCTAssertEqual(quota.metrics[1].remainingLabel, "85 credits left")
        XCTAssertEqual(quota.metrics[1].resetsAt, Date(timeIntervalSince1970: bonusExpiryEpoch))

        XCTAssertEqual(quota.metrics[2].label, "Overage")
        XCTAssertNil(quota.metrics[2].remainingPercent)
        XCTAssertEqual(quota.metrics[2].remainingLabel, "$1.25")
    }

    func testKiroMalformedPayloadsAndHTTPErrorsMapCleanly() throws {
        for badJSON in ["not-json", "{}", "{\"usageBreakdownList\":[]}"] {
            XCTAssertThrowsError(try DirectAPIBalancePoller.parseKiroQuota(data: Data(badJSON.utf8))) { error in
                guard case .malformedResponse = error as? DirectAPIBalanceError else {
                    XCTFail("Expected malformedResponse for \(badJSON), got \(error)")
                    return
                }
            }
        }

        let capturedRequests = LockedList<URLRequest>()
        let token = "kiro_fetch_token_12345"
        let quota = try DirectAPIBalancePoller.fetchBalance(
            for: "kiro",
            apiKey: token,
            runner: { request in
                capturedRequests.append(request)
                return DirectAPIHTTPResponse(statusCode: 200, body: Data(Self.kiroFreeUsageLimitsJSON.utf8))
            }
        )
        XCTAssertEqual(quota.plan, "Free")
        XCTAssertNotNil(quota.metrics.first?.resetsAt)

        let request = try XCTUnwrap(capturedRequests.snapshot().first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.absoluteString, DirectAPIBalancePoller.kiroUsageLimitsURLString)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(token)")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Amz-Target"), "AmazonCodeWhispererService.GetUsageLimits")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/x-amz-json-1.0")
        XCTAssertFalse(request.httpShouldHandleCookies)

        assertKiroHTTPErrorMapping(token: token)
    }

    func testKiroCredentialResolutionPriority() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let kiroDB = dir.appending(component: "data.sqlite3")
        try writeKiroAuthDB(
            at: kiroDB,
            rows: ["kirocli:odic:token": "{\"access_token\":\"kiro_local_db_token\"}"]
        )
        let missingConfig = dir.appending(component: "missing.json")
        let keychain = DirectAPIMockKeychain()
        XCTAssertTrue(keychain.saveKey("kiro_keychain_override", account: KeychainStore.providerAccount(for: "kiro")))

        let fromEnv = ProviderCredentialRegistry.resolveCredential(
            for: "kiro",
            keychain: keychain,
            environment: ["KIRO_API_KEY": "kiro_env_token"],
            localConfigURL: missingConfig,
            kiroDatabaseURL: kiroDB
        )
        XCTAssertEqual(fromEnv.key, "kiro_env_token")
        XCTAssertEqual(fromEnv.source, .environment)

        let fromLocal = ProviderCredentialRegistry.resolveCredential(
            for: "kiro",
            keychain: keychain,
            environment: [:],
            localConfigURL: missingConfig,
            kiroDatabaseURL: kiroDB
        )
        XCTAssertEqual(fromLocal.key, "kiro_local_db_token")
        XCTAssertEqual(fromLocal.source, .localConfig)

        let fromKeychain = ProviderCredentialRegistry.resolveCredential(
            for: "kiro",
            keychain: keychain,
            environment: [:],
            localConfigURL: missingConfig,
            kiroDatabaseURL: dir.appending(component: "nonexistent.sqlite3")
        )
        XCTAssertEqual(fromKeychain.key, "kiro_keychain_override")
        XCTAssertEqual(fromKeychain.source, .keychain)
    }

    func testTokscaleServiceProbesKiroNativelyWithoutTokscaleCLI() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let kiroDB = dir.appending(component: "data.sqlite3")
        try writeKiroAuthDB(
            at: kiroDB,
            rows: ["kirocli:odic:token": "{\"access_token\":\"kiro_local_db_token\"}"]
        )
        let missingConfig = dir.appending(component: "missing.json")
        let service = TokscaleService(
            keychain: DirectAPIMockKeychain(),
            localConfigURL: missingConfig,
            kiroDatabaseURL: kiroDB,
            environmentProvider: { [:] },
            shellWhichProvider: { _ in nil },
            isExecutableFile: { _ in false },
            commandRunner: { _, _, _, _ in
                XCTFail("Native Kiro probe must not invoke tokscale CLI")
                throw TokscaleError.binaryNotFound
            },
            directAPIResponseRunner: { request in
                XCTAssertEqual(request.url?.absoluteString, DirectAPIBalancePoller.kiroUsageLimitsURLString)
                return DirectAPIHTTPResponse(statusCode: 200, body: Data(Self.kiroSimpleProJSON.utf8))
            }
        )

        let done = expectation(description: "kiro probe completes")
        var probeResult: Result<ProviderConnectionProbeResult, Error>?
        service.testProviderConnection(forProvider: "kiro", authMode: .apiKey) { result in
            probeResult = result
            done.fulfill()
        }
        wait(for: [done], timeout: 5)

        let probe = try XCTUnwrap(probeResult).get()
        XCTAssertEqual(probe.providerKey, "kiro")
        XCTAssertEqual(probe.source, .localConfig)
        XCTAssertEqual(probe.status, .connectedWithQuota)
        XCTAssertEqual(probe.quotas.first?.canonicalKey, "kiro")
    }
}

private extension KiroQuotaPollerTests {
    static let kiroFreeUsageLimitsJSON = """
    {
      "daysUntilReset": 9,
      "subscriptionInfo": { "subscriptionTitle": "KIRO FREE" },
      "usageBreakdownList": [
        { "resourceType": "CREDIT", "currentUsage": 10, "usageLimit": 50 }
      ]
    }
    """

    static let kiroSimpleProJSON = """
    {
      "daysUntilReset": 11,
      "subscriptionInfo": { "subscriptionTitle": "KIRO PRO" },
      "usageBreakdownList": [
        { "resourceType": "CREDIT", "currentUsage": 130, "usageLimit": 500 }
      ]
    }
    """

    static func kiroProUsageLimitsJSON(resetEpoch: Double, bonusExpiryEpoch: Double) -> String {
        """
        {
          "daysUntilReset": 11,
          "nextDateReset": \(resetEpoch),
          "subscriptionInfo": {
            "subscriptionTitle": "KIRO PRO",
            "type": "Q_DEVELOPER_STANDALONE_PRO"
          },
          "usageBreakdownList": [
            {
              "resourceType": "CREDIT",
              "currentUsage": 130,
              "currentUsageWithPrecision": 130.0,
              "usageLimit": 500,
              "usageLimitWithPrecision": 500.0,
              "nextDateReset": \(resetEpoch),
              "freeTrialInfo": {
                "freeTrialStatus": "ACTIVE",
                "currentUsageWithPrecision": 15.0,
                "usageLimitWithPrecision": 50.0,
                "freeTrialExpiry": \(bonusExpiryEpoch)
              },
              "bonuses": [
                {
                  "status": "ACTIVE",
                  "currentUsage": 0,
                  "usageLimit": 50,
                  "expiresAt": \(bonusExpiryEpoch)
                }
              ],
              "currentOveragesWithPrecision": 12.0,
              "overageCharges": 1.25,
              "currency": "USD"
            }
          ]
        }
        """
    }

    func assertKiroHTTPErrorMapping(token: String) {
        for statusCode in [401, 403] {
            XCTAssertThrowsError(try DirectAPIBalancePoller.fetchBalance(
                for: "kiro",
                apiKey: token,
                runner: { _ in DirectAPIHTTPResponse(statusCode: statusCode, body: Data()) }
            )) { error in
                let categorized = DirectAPIBalancePoller.categorizeError(error)
                XCTAssertEqual(categorized?.category, .authExpired)
                XCTAssertEqual(categorized?.exitCode, Int32(statusCode))
            }
        }

        XCTAssertThrowsError(try DirectAPIBalancePoller.fetchBalance(
            for: "kiro",
            apiKey: token,
            runner: { _ in DirectAPIHTTPResponse(statusCode: 429, body: Data(), retryAfter: 30) }
        )) { error in
            let categorized = DirectAPIBalancePoller.categorizeError(error)
            XCTAssertEqual(categorized?.category, .rateLimited)
            XCTAssertEqual(categorized?.exitCode, 429)
        }
    }

    func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-kiro-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func writeKiroAuthDB(at url: URL, rows: [String: String]) throws {
        var database: OpaquePointer?
        let openRC = sqlite3_open(url.path(percentEncoded: false), &database)
        XCTAssertEqual(openRC, SQLITE_OK)
        defer { sqlite3_close(database) }

        let createSQL = "CREATE TABLE auth_kv (key TEXT PRIMARY KEY, value TEXT);"
        XCTAssertEqual(sqlite3_exec(database, createSQL, nil, nil, nil), SQLITE_OK)

        for (key, value) in rows {
            var stmt: OpaquePointer?
            let insertSQL = "INSERT INTO auth_kv (key, value) VALUES (?, ?);"
            XCTAssertEqual(sqlite3_prepare_v2(database, insertSQL, -1, &stmt, nil), SQLITE_OK)
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, key, -1, ReadOnlySQLite.transient)
            sqlite3_bind_text(stmt, 2, value, -1, ReadOnlySQLite.transient)
            XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
        }
    }
}
