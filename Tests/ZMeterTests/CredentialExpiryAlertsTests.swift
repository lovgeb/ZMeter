import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

private actor AuthWebhookBodyRecorder {
    private var bodies: [Data] = []

    func record(_ body: Data?) -> Int {
        if let body {
            bodies.append(body)
        }
        return bodies.count
    }

    func snapshot() -> [Data] {
        bodies
    }
}

private enum CredentialExpiryTestFixtures {
    static let baseDate = Date(timeIntervalSince1970: 1_750_000_000)

    static func authExpired(
        source: QuotaSource = .omp,
        at date: Date = baseDate
    ) -> SourceHealth {
        SourceHealth.failed(
            source: source,
            error: TokscaleError.executionFailed(exitCode: 401, message: "Unauthorized: token expired"),
            at: date
        )
    }

    static func timeout(
        source: QuotaSource = .omp,
        at date: Date = baseDate
    ) -> SourceHealth {
        SourceHealth.failed(
            source: source,
            error: TokscaleError.timedOut(tool: source.rawValue, seconds: 15),
            at: date
        )
    }
}

final class CredentialExpiryAlertsTests: XCTestCase {
    func testQuotaDisplaySettingsNotifyOnAuthExpiredBackwardCompatibleDecoding() throws {
        let legacyJSON = """
        {
          "alertsEnabled": true,
          "lowThresholdPercent": 15,
          "notifyOnReset": false
        }
        """
        let legacy = try JSONDecoder().decode(QuotaDisplaySettings.self, from: Data(legacyJSON.utf8))
        XCTAssertTrue(legacy.alertsEnabled)
        XCTAssertFalse(legacy.notifyOnReset)
        XCTAssertTrue(legacy.notifyOnAuthExpired)

        let explicitFalseJSON = """
        {
          "alertsEnabled": true,
          "notifyOnAuthExpired": false
        }
        """
        let decodedFalse = try JSONDecoder().decode(
            QuotaDisplaySettings.self,
            from: Data(explicitFalseJSON.utf8)
        )
        XCTAssertFalse(decodedFalse.notifyOnAuthExpired)

        var settings = QuotaDisplaySettings.default
        XCTAssertTrue(settings.notifyOnAuthExpired)
        settings.setNotifyOnAuthExpired(false)
        XCTAssertFalse(settings.hasCustomized)
        XCTAssertFalse(settings.notifyOnAuthExpired)
        XCTAssertFalse(settings.sanitized.notifyOnAuthExpired)

        let suiteName = "ZMeterAuthExpirySettingsTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        QuotaDisplayPersistence.save(settings, to: defaults)
        let reloaded = QuotaDisplayPersistence.load(from: defaults)
        XCTAssertEqual(reloaded, settings)
        XCTAssertFalse(reloaded.notifyOnAuthExpired)
    }

    func testQuotaAlertEvaluatorAuthExpiredEdgeTriggeringAndDeduplication() {
        var evaluator = QuotaAlertEvaluator()
        let baseDate = CredentialExpiryTestFixtures.baseDate
        let settings = QuotaDisplaySettings(
            alertsEnabled: true,
            lowThresholdPercent: 15,
            notifyOnReset: true,
            notifyOnAuthExpired: true
        )

        // Cold-launch auth failure for a never-healthy source is suppressed
        let coldLaunch = evaluator.evaluateSourceHealth(
            [CredentialExpiryTestFixtures.authExpired(source: .omp, at: baseDate)],
            settings: settings
        )
        XCTAssertTrue(coldLaunch.isEmpty)

        // Transition healthy -> authExpired emits one event
        _ = evaluator.evaluateSourceHealth(
            [.healthy(source: .omp, at: baseDate.addingTimeInterval(60))],
            settings: settings
        )
        let firstExpiry = evaluator.evaluateSourceHealth(
            [CredentialExpiryTestFixtures.authExpired(source: .omp, at: baseDate.addingTimeInterval(120))],
            settings: settings
        )
        XCTAssertEqual(firstExpiry, [
            QuotaAlertEvent(
                providerKey: "omp",
                providerName: "OAuth Quota",
                window: .session,
                kind: .authExpired(source: .omp, reauthCommand: "omp login")
            )
        ])

        // Repeated authExpired and intervening timeout stay deduplicated
        XCTAssertTrue(
            evaluator.evaluateSourceHealth(
                [CredentialExpiryTestFixtures.authExpired(source: .omp, at: baseDate.addingTimeInterval(180))],
                settings: settings
            ).isEmpty
        )
        XCTAssertTrue(
            evaluator.evaluateSourceHealth(
                [CredentialExpiryTestFixtures.timeout(source: .omp, at: baseDate.addingTimeInterval(240))],
                settings: settings
            ).isEmpty
        )
        XCTAssertTrue(
            evaluator.evaluateSourceHealth(
                [CredentialExpiryTestFixtures.authExpired(source: .omp, at: baseDate.addingTimeInterval(300))],
                settings: settings
            ).isEmpty
        )
    }

    func testQuotaAlertEvaluatorAuthExpiredRearmsAfterHealthyRefresh() {
        var evaluator = QuotaAlertEvaluator()
        let baseDate = CredentialExpiryTestFixtures.baseDate
        let settings = QuotaDisplaySettings(alertsEnabled: true, notifyOnAuthExpired: true)

        _ = evaluator.evaluateSourceHealth([.healthy(source: .omp, at: baseDate)], settings: settings)
        let first = evaluator.evaluateSourceHealth(
            [CredentialExpiryTestFixtures.authExpired(source: .omp, at: baseDate.addingTimeInterval(60))],
            settings: settings
        )
        XCTAssertEqual(first.count, 1)

        // Healthy refresh clears deduplication and re-arms
        XCTAssertTrue(
            evaluator.evaluateSourceHealth(
                [.healthy(source: .omp, at: baseDate.addingTimeInterval(120))],
                settings: settings
            ).isEmpty
        )

        let second = evaluator.evaluateSourceHealth(
            [CredentialExpiryTestFixtures.authExpired(source: .omp, at: baseDate.addingTimeInterval(180))],
            settings: settings
        )
        XCTAssertEqual(second.count, 1)
        XCTAssertEqual(second.first?.kind, .authExpired(source: .omp, reauthCommand: "omp login"))
    }

    func testQuotaAlertEvaluatorAuthExpiredRespectsSettingsToggles() {
        var evaluator = QuotaAlertEvaluator()
        let baseDate = CredentialExpiryTestFixtures.baseDate

        let alertsOff = QuotaDisplaySettings(alertsEnabled: false, notifyOnAuthExpired: true)
        _ = evaluator.evaluateSourceHealth([.healthy(source: .omp, at: baseDate)], settings: alertsOff)
        XCTAssertTrue(
            evaluator.evaluateSourceHealth(
                [CredentialExpiryTestFixtures.authExpired(source: .omp, at: baseDate.addingTimeInterval(60))],
                settings: alertsOff
            ).isEmpty
        )

        var authToggleEvaluator = QuotaAlertEvaluator()
        let authAlertsOff = QuotaDisplaySettings(alertsEnabled: true, notifyOnAuthExpired: false)
        _ = authToggleEvaluator.evaluateSourceHealth(
            [.healthy(source: .tokscale, at: baseDate)],
            settings: authAlertsOff
        )
        XCTAssertTrue(
            authToggleEvaluator.evaluateSourceHealth(
                [CredentialExpiryTestFixtures.authExpired(source: .tokscale, at: baseDate.addingTimeInterval(60))],
                settings: authAlertsOff
            ).isEmpty
        )
    }
}

final class CredentialExpiryDeliveryAndBannerTests: XCTestCase {
    func testQuotaNotificationContentBuilderAuthExpiredENAndZH() {
        let ompEvent = QuotaAlertEvent(
            providerKey: "omp",
            providerName: "OAuth Quota",
            window: .session,
            kind: .authExpired(source: .omp, reauthCommand: "omp login")
        )

        let englishCopy = QuotaNotificationContentBuilder.content(for: ompEvent, chinese: false)
        XCTAssertEqual(englishCopy.title, "OAuth Quota credentials expired")
        XCTAssertEqual(englishCopy.body, "Run omp login in Terminal · Click to open ZMeter")

        let chineseCopy = QuotaNotificationContentBuilder.content(for: ompEvent, chinese: true)
        XCTAssertTrue(chineseCopy.title.contains("凭据已过期"))
        XCTAssertTrue(chineseCopy.body.contains("omp login"))
        XCTAssertTrue(chineseCopy.body.contains("点击打开 ZMeter"))

        let extEvent = QuotaAlertEvent(
            providerKey: "extension:acme",
            providerName: "acme",
            window: .session,
            kind: .authExpired(source: .localExtension(id: "acme"), reauthCommand: nil)
        )
        let extEnglish = QuotaNotificationContentBuilder.content(for: extEvent, chinese: false)
        XCTAssertEqual(extEnglish.title, "acme credentials expired")
        XCTAssertEqual(extEnglish.body, "Sign in again in Providers & Keys · Click to open ZMeter")

        let extChinese = QuotaNotificationContentBuilder.content(for: extEvent, chinese: true)
        XCTAssertEqual(extChinese.title, "acme 凭据已过期")
        XCTAssertTrue(extChinese.body.contains("服务商与密钥"))
    }

    func testQuotaWebhookPayloadBuilderAuthExpiredSlackAndJSON() throws {
        let now = CredentialExpiryTestFixtures.baseDate
        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current

        let authEvent = QuotaAlertEvent(
            providerKey: "omp",
            providerName: "OAuth Quota",
            window: .session,
            kind: .authExpired(source: .omp, reauthCommand: "omp login")
        )

        let slackEN = QuotaWebhookPayloadBuilder.slackPayload(
            for: authEvent,
            chinese: false,
            calendar: utcCalendar
        )
        XCTAssertTrue(slackEN.text.contains("OAuth Quota"))
        XCTAssertTrue(slackEN.text.contains("credentials expired"))
        XCTAssertTrue(slackEN.text.contains("omp login"))

        let slackZH = QuotaWebhookPayloadBuilder.slackPayload(
            for: authEvent,
            chinese: true,
            calendar: utcCalendar
        )
        XCTAssertTrue(slackZH.text.contains("凭据已过期"))
        XCTAssertTrue(slackZH.text.contains("omp login"))

        let jsonData = try QuotaWebhookPayloadBuilder.encodeBody(
            for: authEvent,
            format: .json,
            now: now,
            chinese: false,
            calendar: utcCalendar
        )
        let decoded = try JSONDecoder().decode(JSONWebhookPayload.self, from: jsonData)
        XCTAssertEqual(decoded.source, "zmeter")
        XCTAssertEqual(decoded.type, "auth_expired")
        XCTAssertEqual(decoded.providerKey, "omp")
        XCTAssertEqual(decoded.providerName, "OAuth Quota")
        XCTAssertNil(decoded.window)
        XCTAssertNil(decoded.remainingPercent)
        XCTAssertNil(decoded.thresholdPercent)
        XCTAssertNil(decoded.resetsAt)
        XCTAssertEqual(decoded.reauthCommand, "omp login")
        XCTAssertEqual(decoded.timestamp, QuotaWebhookPayloadBuilder.iso8601Timestamp(now))
        XCTAssertTrue(decoded.message.contains("omp login"))
    }

    func testQuotaHealthStateAndDashboardBannerAuthExpiredHelpers() {
        let baseDate = CredentialExpiryTestFixtures.baseDate
        let expired = CredentialExpiryTestFixtures.authExpired(source: .omp, at: baseDate)
        let timeout = CredentialExpiryTestFixtures.timeout(source: .tokscale, at: baseDate)

        let timeoutOnly = QuotaHealthState(sources: [timeout], isStale: true, isDismissed: false)
        XCTAssertFalse(timeoutOnly.hasAuthExpired)
        XCTAssertTrue(timeoutOnly.authExpiredSources.isEmpty)

        let mixed = QuotaHealthState(sources: [timeout, expired], isStale: true, isDismissed: false)
        XCTAssertTrue(mixed.hasAuthExpired)
        XCTAssertEqual(mixed.authExpiredSources, [expired])

        let titleWithAge = DashboardView.quotaAuthExpiredTitle(
            lastSuccessfulQuotaFetch: baseDate.addingTimeInterval(-12 * 60),
            now: baseDate,
            chinese: false
        )
        XCTAssertEqual(titleWithAge, "Credentials expired · 12m ago")

        let titleNoAgeZH = DashboardView.quotaAuthExpiredTitle(
            lastSuccessfulQuotaFetch: nil,
            now: baseDate,
            chinese: true
        )
        XCTAssertEqual(titleNoAgeZH, "凭据已过期")

        let detailEN = DashboardView.quotaAuthExpiredDetail(sources: [expired], chinese: false)
        XCTAssertEqual(
            detailEN,
            "OAuth Quota session expired. Sign in again to resume live quota tracking."
        )

        let extExpired = CredentialExpiryTestFixtures.authExpired(
            source: .localExtension(id: "custom-cli"),
            at: baseDate
        )
        XCTAssertEqual(DashboardView.quotaAuthExpiredCommands(sources: [expired, extExpired]), ["omp login"])
    }

    @MainActor
    func testStoreApplyQuotaFetchResultDeliversAuthExpiredOnFailureAndSuccessBranches() async throws {
        let suiteName = "ZMeterStoreAuthExpiryTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let fixedNow = CredentialExpiryTestFixtures.baseDate
        let recorder = AuthWebhookBodyRecorder()
        let firstExp = expectation(description: "Auth expired webhook delivered on failure branch")
        let secondExp = expectation(description: "Auth expired webhook delivered on success partial failure")
        let client = makeAuthWebhookClient(fixedNow: fixedNow, recorder: recorder, expectations: [firstExp, secondExp])

        let store = Store(defaults: defaults, keychain: InMemoryAPIKeyStore(), webhookClient: client, now: { fixedNow })
        store.notificationAuthStatus = .denied
        store.setQuotaAlertsEnabled(true)
        store.setQuotaAlertNotifyOnAuthExpired(true)
        let dest = WebhookDestination(label: "Alerts", format: .json, isEnabled: true, providerKey: nil)
        let saveError = await store.saveWebhookDestination(dest, rawURL: "https://example.com/hooks/zmeter")
        XCTAssertNil(saveError)

        let healthy = QuotaFetchResult(
            quotas: [],
            unavailableProviders: [],
            sourceHealth: [.healthy(source: .omp, at: fixedNow)]
        )
        let authError = TokscaleError.executionFailed(exitCode: 401, message: "Unauthorized: token expired")

        store.applyQuotaFetchResult(.success(healthy), at: fixedNow)
        let failedHealth = [SourceHealth.failed(source: .omp, error: authError, at: fixedNow.addingTimeInterval(60))]
        store.applyQuotaFetchResult(
            .failure(QuotaFetchFailure(underlying: authError, sourceHealth: failedHealth)),
            at: fixedNow.addingTimeInterval(60)
        )
        XCTAssertTrue(store.quotaHealth.hasAuthExpired)
        await fulfillment(of: [firstExp], timeout: 2.0)

        store.applyQuotaFetchResult(.success(healthy), at: fixedNow.addingTimeInterval(120))
        let partialHealth = [
            SourceHealth.healthy(source: .tokscale, at: fixedNow.addingTimeInterval(180)),
            SourceHealth.failed(source: .omp, error: authError, at: fixedNow.addingTimeInterval(180))
        ]
        store.applyQuotaFetchResult(
            .success(QuotaFetchResult(quotas: [], unavailableProviders: [], sourceHealth: partialHealth)),
            at: fixedNow.addingTimeInterval(180)
        )
        XCTAssertTrue(store.quotaHealth.hasAuthExpired)
        await fulfillment(of: [secondExp], timeout: 2.0)

        let payloads = try await recorder.snapshot().map { try JSONDecoder().decode(JSONWebhookPayload.self, from: $0) }
        XCTAssertEqual(payloads.count, 2)
        XCTAssertTrue(payloads.allSatisfy { $0.type == "auth_expired" && $0.reauthCommand == "omp login" })
    }

    private func makeAuthWebhookClient(
        fixedNow: Date,
        recorder: AuthWebhookBodyRecorder,
        expectations: [XCTestExpectation]
    ) -> QuotaWebhookDeliveryClient {
        QuotaWebhookDeliveryClient(
            clock: { fixedNow },
            requestHandler: { request in
                let count = await recorder.record(request.httpBody)
                let url = try XCTUnwrap(request.url)
                let response = try XCTUnwrap(
                    HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
                )
                if count >= 1, count <= expectations.count {
                    expectations[count - 1].fulfill()
                }
                return (Data(), response)
            }
        )
    }
}
