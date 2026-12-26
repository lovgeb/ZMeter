import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

private actor CapturedWebhookRequestStore {
    struct Entry: Sendable {
        let url: String
        let body: String
    }

    private(set) var entries: [Entry] = []

    func record(url: String, body: String) {
        entries.append(Entry(url: url, body: body))
    }

    func snapshot() -> [Entry] { entries }
}

final class InMemoryAPIKeyStore: APIKeyStoring {
    private var storage: [String: String] = [:]

    func readKey(account: String) -> String? {
        guard let raw = storage[account]?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        return raw
    }

    @discardableResult
    func saveKey(_ value: String, account: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        storage[account] = trimmed
        return true
    }

    @discardableResult
    func deleteKey(account: String) -> Bool {
        storage.removeValue(forKey: account)
        return true
    }
}

final class WebhookAlertsDecouplingTests: XCTestCase {
    private func makeQuota(
        provider: String = "Claude",
        session: Double?,
        weekly: Double?,
        sessionReset: Date? = nil,
        weeklyReset: Date? = nil
    ) -> ProviderQuota {
        ProviderQuota(
            provider: provider,
            plan: "",
            sessionRemainingPercent: session,
            sessionResetsAt: sessionReset,
            weeklyRemainingPercent: weekly,
            weeklyResetsAt: weeklyReset,
            metrics: []
        )
    }

    private func makeCapturingClient(
        fixedNow: Date,
        store: CapturedWebhookRequestStore,
        expectation: XCTestExpectation
    ) -> QuotaWebhookDeliveryClient {
        QuotaWebhookDeliveryClient(
            clock: { fixedNow },
            requestHandler: { request in
                let urlString = request.url?.absoluteString ?? ""
                let bodyText = request.httpBody.flatMap { String(bytes: $0, encoding: .utf8) } ?? ""
                await store.record(url: urlString, body: bodyText)
                expectation.fulfill()
                let url = try XCTUnwrap(request.url)
                let response = try XCTUnwrap(
                    HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
                )
                return (Data(), response)
            }
        )
    }

    func testEvaluatorActivatesForEnabledWebhookWithSavedURLWhenDesktopAlertsOff() {
        var evaluator = QuotaAlertEvaluator()
        let baseDate = Date(timeIntervalSince1970: 1_750_000_000)
        let cycle1Reset = baseDate.addingTimeInterval(3600)
        let cycle2Reset = baseDate.addingTimeInterval(21600)
        let webhook = WebhookDestination(label: "Ops Slack", format: .slack, isEnabled: true)
        let settings = QuotaDisplaySettings(
            alertsEnabled: false,
            lowThresholdPercent: 15,
            notifyOnReset: true,
            webhookDestinations: [webhook]
        )

        // Cold-start baseline records state without emitting alerts even when weekly starts low.
        let baseline = evaluator.evaluate(
            quotas: [makeQuota(session: 40, weekly: 10, sessionReset: cycle1Reset)],
            settings: settings,
            configuredWebhookIDs: [webhook.id],
            now: baseDate
        )
        XCTAssertTrue(baseline.isEmpty)

        // Crossing threshold fires .low even though desktop alerts are off.
        let lowEvents = evaluator.evaluate(
            quotas: [makeQuota(session: 12, weekly: 9, sessionReset: cycle1Reset)],
            settings: settings,
            configuredWebhookIDs: [webhook.id],
            now: baseDate.addingTimeInterval(300)
        )
        XCTAssertEqual(lowEvents, [
            QuotaAlertEvent(
                providerKey: "claude",
                providerName: "Claude",
                window: .session,
                kind: .low(remainingPercent: 12, thresholdPercent: 15, resetsAt: cycle1Reset)
            )
        ])

        // Reset transition fires .reset when notifyOnReset is true.
        let resetEvents = evaluator.evaluate(
            quotas: [makeQuota(session: 100, weekly: 9, sessionReset: cycle2Reset)],
            settings: settings,
            configuredWebhookIDs: [webhook.id],
            now: baseDate.addingTimeInterval(4000)
        )
        XCTAssertEqual(resetEvents, [
            QuotaAlertEvent(
                providerKey: "claude",
                providerName: "Claude",
                window: .session,
                kind: .reset(remainingPercent: 100, resetsAt: cycle2Reset)
            )
        ])
    }

    func testEvaluatorSuppressesWhenWebhookHasNoSavedURLOrIsDisabled() {
        var evaluator = QuotaAlertEvaluator()
        let baseDate = Date(timeIntervalSince1970: 1_750_000_000)
        let enabledNoURL = WebhookDestination(label: "Missing URL", format: .slack, isEnabled: true)
        let disabledWithURL = WebhookDestination(label: "Disabled", format: .json, isEnabled: false)
        let settings = QuotaDisplaySettings(
            alertsEnabled: false,
            lowThresholdPercent: 15,
            notifyOnReset: true,
            webhookDestinations: [enabledNoURL, disabledWithURL]
        )

        _ = evaluator.evaluate(
            quotas: [makeQuota(session: 50, weekly: 80)],
            settings: settings,
            configuredWebhookIDs: [disabledWithURL.id],
            now: baseDate
        )
        let drop = evaluator.evaluate(
            quotas: [makeQuota(session: 10, weekly: 80)],
            settings: settings,
            configuredWebhookIDs: [disabledWithURL.id],
            now: baseDate.addingTimeInterval(300)
        )
        XCTAssertTrue(drop.isEmpty)

        // Enabling the webhook while quota is already low must not emit a historical alert storm.
        var enabledLater = settings
        enabledLater.setWebhookDestinationEnabled(true, id: disabledWithURL.id)
        let afterEnable = evaluator.evaluate(
            quotas: [makeQuota(session: 9, weekly: 80)],
            settings: enabledLater,
            configuredWebhookIDs: [disabledWithURL.id],
            now: baseDate.addingTimeInterval(600)
        )
        XCTAssertTrue(afterEnable.isEmpty)
    }

    @MainActor
    func testWebhookOnlyPipelineDeliversAlertsWithoutDesktopNotificationsOrAuthPrompt() async throws {
        let suiteName = "ZMeterWebhookOnlyPipeline.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let fixedNow = Date(timeIntervalSince1970: 1_750_000_000)
        let captured = CapturedWebhookRequestStore()
        let deliveryExp = expectation(description: "Webhook delivered low-quota alert")
        let client = makeCapturingClient(fixedNow: fixedNow, store: captured, expectation: deliveryExp)
        let store = Store(defaults: defaults, keychain: InMemoryAPIKeyStore(), webhookClient: client, now: { fixedNow })

        var desktopEvents: [QuotaAlertEvent] = []
        var authRequestCount = 0
        store.notificationManager.onDeliverEvent = { desktopEvents.append($0) }
        store.notificationManager.onRequestAuthorization = { authRequestCount += 1 }

        let webhook = WebhookDestination(label: "Ops Slack", format: .slack, isEnabled: true)
        let secretURL = "https://hooks.slack.com/services/T1/B1/OPS_ONLY_SECRET"
        let saveError = await store.saveWebhookDestination(webhook, rawURL: secretURL)
        XCTAssertNil(saveError)
        XCTAssertFalse(store.quotaSettings.alertsEnabled)

        store.quotas = [makeQuota(session: 40, weekly: 80)]
        store.evaluateAndDeliverAlerts(now: fixedNow)

        store.quotas = [makeQuota(session: 10, weekly: 80)]
        store.evaluateAndDeliverAlerts(now: fixedNow.addingTimeInterval(300))

        await fulfillment(of: [deliveryExp], timeout: 2.0)
        let requests = await captured.snapshot()
        XCTAssertEqual(requests.map(\.url), [secretURL])
        XCTAssertTrue(desktopEvents.isEmpty)
        XCTAssertEqual(authRequestCount, 0)
    }

    @MainActor
    func testDeliverAlertEventsRoutesDesktopNotificationsOnlyWhenAlertsEnabled() {
        let suiteName = "ZMeterAlertRouting.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            return XCTFail("Failed to create isolated UserDefaults suite")
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let fixedNow = Date(timeIntervalSince1970: 1_750_000_000)
        let store = Store(defaults: defaults, keychain: InMemoryAPIKeyStore(), now: { fixedNow })
        var desktopEvents: [QuotaAlertEvent] = []
        store.notificationManager.onDeliverEvent = { desktopEvents.append($0) }

        let event = QuotaAlertEvent(
            providerKey: "claude",
            providerName: "Claude",
            window: .session,
            kind: .low(remainingPercent: 10, thresholdPercent: 15, resetsAt: nil)
        )

        store.deliverAlertEvents([event], now: fixedNow)
        XCTAssertTrue(desktopEvents.isEmpty)

        store.setQuotaAlertsEnabled(true)
        store.deliverAlertEvents([event], now: fixedNow)
        XCTAssertEqual(desktopEvents, [event])
    }

    @MainActor
    func testSendTestWebhookUsesDraftFieldsAndDraftURLWithoutMutatingKeychain() async throws {
        let suiteName = "ZMeterDraftWebhookTest.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let fixedNow = Date(timeIntervalSince1970: 1_750_000_000)
        let captured = CapturedWebhookRequestStore()
        let testExp = expectation(description: "Draft test webhook delivered")
        let client = makeCapturingClient(fixedNow: fixedNow, store: captured, expectation: testExp)
        let keychain = InMemoryAPIKeyStore()
        let store = Store(defaults: defaults, keychain: keychain, webhookClient: client, now: { fixedNow })

        let saved = WebhookDestination(label: "Prod Slack", format: .slack, isEnabled: true, providerKey: nil)
        let savedURL = "https://hooks.slack.com/services/T1/B1/SAVED_PROD_SECRET"
        let draftURL = "https://staging.example.com/webhooks/DRAFT_SECRET_TOKEN"
        let saveError = await store.saveWebhookDestination(saved, rawURL: savedURL)
        XCTAssertNil(saveError)

        let draft = WebhookDestination(
            id: saved.id,
            label: "Staging JSON",
            format: .json,
            isEnabled: true,
            providerKey: "claude"
        )
        let error = await store.sendTestWebhook(
            id: saved.id,
            draftDestination: draft,
            draftURL: draftURL,
            allowSavedURLFallback: true
        )
        XCTAssertNil(error)

        await fulfillment(of: [testExp], timeout: 2.0)
        let requests = await captured.snapshot()
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests.first?.url, draftURL)
        XCTAssertTrue(requests.first?.body.contains("\"type\":\"test\"") == true)
        XCTAssertTrue(requests.first?.body.contains("Staging JSON") == true)
        XCTAssertTrue(requests.first?.body.contains("\"providerKey\":\"claude\"") == true)

        // Keychain and persisted settings must remain completely untouched.
        XCTAssertEqual(keychain.readKey(account: saved.keychainAccount), savedURL)
        XCTAssertEqual(store.quotaSettings.webhookDestinations, [saved])

        // Both saved and draft URLs must be redacted in ZMeterLogger.
        XCTAssertFalse(ZMeterLogger.redact("leaked \(savedURL)").contains("SAVED_PROD_SECRET"))
        XCTAssertFalse(ZMeterLogger.redact("leaked \(draftURL)").contains("DRAFT_SECRET_TOKEN"))
    }

    @MainActor
    func testSendTestWebhookRejectsEmptyDraftWhenSavedFallbackDisabled() async throws {
        let suiteName = "ZMeterDraftWebhookNoFallback.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let keychain = InMemoryAPIKeyStore()
        let store = Store(defaults: defaults, keychain: keychain)
        let saved = WebhookDestination(label: "Ops Slack", format: .slack, isEnabled: true)
        let savedURL = "https://hooks.slack.com/services/T1/B1/KEPT_SECRET"
        let saveError = await store.saveWebhookDestination(saved, rawURL: savedURL)
        XCTAssertNil(saveError)

        let error = await store.sendTestWebhook(
            id: saved.id,
            draftDestination: saved,
            draftURL: nil,
            allowSavedURLFallback: false
        )
        XCTAssertEqual(error, .empty)
        XCTAssertEqual(keychain.readKey(account: saved.keychainAccount), savedURL)
    }

    func testNewAlertAndWebhookStringsLocalized() {
        XCTAssertEqual(L("Desktop notifications", chinese: true), "桌面通知")
        XCTAssertEqual(
            L("macOS banners only. Active webhooks still fire.", chinese: true),
            "仅控制 macOS 通知横幅，已启用的 Webhook 仍会正常推送。"
        )
        XCTAssertEqual(L("URL marked for removal on Save", chinese: true), "URL 已标记为保存时移除")
        XCTAssertEqual(L("Undo", chinese: true), "撤销")
        XCTAssertEqual(L("Delete %@ and its Keychain URL?", chinese: true), "删除“%@”及其钥匙串中的 URL？")
        XCTAssertEqual(L("Enable %@ webhook", chinese: true), "启用 %@ Webhook")
    }
}
