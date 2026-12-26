import Combine
import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

private final class WebhookBackgroundKeychainDouble: APIKeyStoring {
    private let lock = NSLock()
    private var storage: [String: String] = [:]
    private var _readCount = 0
    private var _saveCount = 0
    private var _deleteCount = 0
    private var _mainThreadCalls = 0
    private var _readAccounts: [String] = []
    private var _shouldFailSave = false
    private var _onRead: ((String) -> Void)?
    private var _onSave: ((String) -> Void)?

    var readCount: Int { lock.withLock { _readCount } }
    var saveCount: Int { lock.withLock { _saveCount } }
    var deleteCount: Int { lock.withLock { _deleteCount } }
    var mainThreadCalls: Int { lock.withLock { _mainThreadCalls } }
    var readAccounts: [String] { lock.withLock { _readAccounts } }

    var shouldFailSave: Bool {
        get { lock.withLock { _shouldFailSave } }
        set { lock.withLock { _shouldFailSave = newValue } }
    }

    var onRead: ((String) -> Void)? {
        get { lock.withLock { _onRead } }
        set { lock.withLock { _onRead = newValue } }
    }

    var onSave: ((String) -> Void)? {
        get { lock.withLock { _onSave } }
        set { lock.withLock { _onSave = newValue } }
    }

    func seed(_ value: String, account: String) {
        lock.withLock { storage[account] = value }
    }

    func resetCounts() {
        lock.withLock {
            _readCount = 0
            _saveCount = 0
            _deleteCount = 0
            _mainThreadCalls = 0
            _readAccounts = []
        }
    }

    func readKey(account: String) -> String? {
        let isMain = Thread.isMainThread
        let hook: ((String) -> Void)? = lock.withLock {
            _readCount += 1
            _readAccounts.append(account)
            if isMain { _mainThreadCalls += 1 }
            return _onRead
        }
        hook?(account)
        return lock.withLock {
            let raw = storage[account]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return raw.isEmpty ? nil : raw
        }
    }

    @discardableResult
    func saveKey(_ value: String, account: String) -> Bool {
        let isMain = Thread.isMainThread
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let hook: ((String) -> Void)? = lock.withLock {
            _saveCount += 1
            if isMain { _mainThreadCalls += 1 }
            return _onSave
        }
        hook?(account)
        return lock.withLock {
            guard !_shouldFailSave, !trimmed.isEmpty else { return false }
            storage[account] = trimmed
            return true
        }
    }

    @discardableResult
    func deleteKey(account: String) -> Bool {
        let isMain = Thread.isMainThread
        return lock.withLock {
            _deleteCount += 1
            if isMain { _mainThreadCalls += 1 }
            storage.removeValue(forKey: account)
            return true
        }
    }
}

private actor BurstWebhookRecorder {
    private var urls: [String] = []
    func record(_ url: String) { urls.append(url) }
    func count() -> Int { urls.count }
}

@MainActor
final class WebhookKeychainCoordinatorTests: XCTestCase {
    private static let fixedNow = Date(timeIntervalSince1970: 1_750_000_000)

    func testWebhookLifecycleRunsAllKeychainIPCOffMainThread() async throws {
        let suiteName = "ZMeterWebhookBG.Lifecycle.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let initialDest = WebhookDestination(label: "Initial", format: .slack, isEnabled: true)
        var initialSettings = QuotaDisplaySettings()
        initialSettings.upsertWebhookDestination(initialDest)
        QuotaDisplayPersistence.save(initialSettings, to: defaults)

        let keychain = WebhookBackgroundKeychainDouble()
        keychain.seed("https://hooks.slack.com/services/T1/B1/INITIAL", account: initialDest.keychainAccount)

        let deliveryExp = expectation(description: "Test and alert deliveries complete")
        deliveryExp.expectedFulfillmentCount = 2
        let client = makeClient(onRequest: { _ in deliveryExp.fulfill() })
        let fixedNow = Self.fixedNow
        let store = Store(defaults: defaults, keychain: keychain, webhookClient: client, now: { fixedNow })

        let startupLoaded = expectation(description: "startup webhook state loaded")
        let sub = store.$webhookConfiguredIDs
            .filter { $0.contains(initialDest.id) }
            .first()
            .sink { _ in startupLoaded.fulfill() }
        await fulfillment(of: [startupLoaded], timeout: 5)
        sub.cancel()
        XCTAssertEqual(keychain.mainThreadCalls, 0)

        let tempFile = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-import-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempFile) }
        let bundle = PortablePreferencesBundle(quotaSettings: initialSettings, subscriptions: [:])
        try PortablePreferencesStore.encode(bundle).write(to: tempFile, options: .atomic)
        _ = store.importPortablePreferences(from: tempFile)

        let testErr = await store.sendTestWebhook(id: initialDest.id)
        XCTAssertNil(testErr)

        let event = QuotaAlertEvent(
            providerKey: "claude",
            providerName: "Claude",
            window: .session,
            kind: .low(remainingPercent: 10, thresholdPercent: 15, resetsAt: nil)
        )
        store.deliverAlertEvents([event], now: fixedNow)
        await fulfillment(of: [deliveryExp], timeout: 5)

        let secondDest = WebhookDestination(label: "Second", format: .json, isEnabled: true)
        let saveErr = await store.saveWebhookDestination(secondDest, rawURL: "https://example.com/hook-2")
        XCTAssertNil(saveErr)
        await store.clearWebhookURL(id: secondDest.id)
        await store.removeWebhookDestination(id: secondDest.id)
        XCTAssertEqual(keychain.mainThreadCalls, 0)
    }

    func testSingleDestinationMutationAvoidsRescanningUnrelatedDestinations() async throws {
        let suiteName = "ZMeterWebhookBG.O1.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let keychain = WebhookBackgroundKeychainDouble()
        let fixedNow = Self.fixedNow
        let store = Store(defaults: defaults, keychain: keychain, now: { fixedNow })

        var destinations: [WebhookDestination] = []
        for idx in 0 ..< 10 {
            let dest = WebhookDestination(label: "Hook \(idx)", format: .json, isEnabled: true)
            destinations.append(dest)
            let err = await store.saveWebhookDestination(dest, rawURL: "https://example.com/hook-\(idx)")
            XCTAssertNil(err)
        }
        XCTAssertEqual(store.webhookConfiguredIDs.count, 10)

        let target = destinations[3]
        keychain.resetCounts()
        let editErr = await store.saveWebhookDestination(target, rawURL: "https://example.com/hook-3-updated")
        XCTAssertNil(editErr)
        XCTAssertEqual(keychain.mainThreadCalls, 0)
        XCTAssertEqual(keychain.readCount, 0)
        XCTAssertEqual(keychain.saveCount, 1)

        keychain.resetCounts()
        await store.clearWebhookURL(id: target.id)
        XCTAssertEqual(keychain.mainThreadCalls, 0)
        XCTAssertEqual(keychain.readCount, 0)
        XCTAssertEqual(keychain.deleteCount, 1)
        XCTAssertFalse(store.hasWebhookURL(for: target.id))

        keychain.resetCounts()
        await store.removeWebhookDestination(id: destinations[4].id)
        XCTAssertEqual(keychain.mainThreadCalls, 0)
        XCTAssertEqual(keychain.readCount, 0)
        XCTAssertEqual(keychain.deleteCount, 1)
        XCTAssertEqual(store.webhookConfiguredIDs.count, 8)
    }

    func testAlertBurstDeduplicatesKeychainReadsAcrossEventsAndDestinations() async throws {
        let suiteName = "ZMeterWebhookBG.Burst.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let keychain = WebhookBackgroundKeychainDouble()
        let recorder = BurstWebhookRecorder()
        let burstExp = expectation(description: "All 20 webhook requests delivered")
        burstExp.expectedFulfillmentCount = 20
        let client = makeClient(onRequest: { url in
            await recorder.record(url)
            burstExp.fulfill()
        })
        let fixedNow = Self.fixedNow
        let store = Store(defaults: defaults, keychain: keychain, webhookClient: client, now: { fixedNow })

        for idx in 0 ..< 5 {
            let dest = WebhookDestination(label: "Burst \(idx)", format: .json, isEnabled: true)
            let err = await store.saveWebhookDestination(dest, rawURL: "https://example.com/burst-\(idx)")
            XCTAssertNil(err)
        }

        keychain.resetCounts()
        let events = (0 ..< 4).map { idx in
            QuotaAlertEvent(
                providerKey: "provider-\(idx)",
                providerName: "Provider \(idx)",
                window: .session,
                kind: .low(remainingPercent: 5, thresholdPercent: 15, resetsAt: nil)
            )
        }
        store.deliverAlertEvents(events, now: fixedNow)
        await fulfillment(of: [burstExp], timeout: 5)

        let deliveredCount = await recorder.count()
        XCTAssertEqual(deliveredCount, 20)
        XCTAssertEqual(keychain.mainThreadCalls, 0)
        XCTAssertEqual(keychain.readCount, 5)
    }

    func testStaleRefreshWebhookKeychainStateDoesNotRevertNewerMutation() async throws {
        let suiteName = "ZMeterWebhookBG.Revision.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let destA = WebhookDestination(label: "Dest A", format: .slack, isEnabled: true)
        var settings = QuotaDisplaySettings()
        settings.upsertWebhookDestination(destA)
        QuotaDisplayPersistence.save(settings, to: defaults)

        let keychain = WebhookBackgroundKeychainDouble()
        let enteredProbe = expectation(description: "stale probe entered keychain read")
        let releaseProbe = DispatchSemaphore(value: 0)
        keychain.onRead = { _ in
            keychain.onRead = nil
            enteredProbe.fulfill()
            releaseProbe.wait()
        }

        let fixedNow = Self.fixedNow
        let store = Store(defaults: defaults, keychain: keychain, now: { fixedNow })
        await fulfillment(of: [enteredProbe], timeout: 5)

        let destB = WebhookDestination(label: "Dest B", format: .json, isEnabled: true)
        let saveTask = Task { @MainActor in
            await store.saveWebhookDestination(destB, rawURL: "https://example.com/dest-b")
        }
        releaseProbe.signal()
        let saveError = await saveTask.value
        XCTAssertNil(saveError)

        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(store.hasWebhookURL(for: destB.id))
        XCTAssertEqual(keychain.mainThreadCalls, 0)
    }

    func testKeychainSaveFailureLeavesDestinationsUnchangedAndReturnsError() async throws {
        let suiteName = "ZMeterWebhookBG.SaveFail.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let keychain = WebhookBackgroundKeychainDouble()
        keychain.shouldFailSave = true
        let fixedNow = Self.fixedNow
        let store = Store(defaults: defaults, keychain: keychain, now: { fixedNow })

        let dest = WebhookDestination(label: "Failing", format: .slack, isEnabled: true)
        let error = await store.saveWebhookDestination(dest, rawURL: "https://hooks.slack.com/services/T1/B1/FAIL")
        XCTAssertEqual(error, .keychainSaveFailed)
        XCTAssertTrue(store.quotaSettings.webhookDestinations.isEmpty)
        XCTAssertFalse(store.hasWebhookURL(for: dest.id))
        XCTAssertEqual(keychain.mainThreadCalls, 0)
    }

    func testRemoveWhileSaveInFlightDoesNotResurrectDestination() async throws {
        let suiteName = "ZMeterWebhookBG.SaveRemoveRace.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let keychain = WebhookBackgroundKeychainDouble()
        let enteredSave = expectation(description: "save entered background keychain write")
        let releaseSave = DispatchSemaphore(value: 0)
        keychain.onSave = { _ in
            keychain.onSave = nil
            enteredSave.fulfill()
            releaseSave.wait()
        }

        let fixedNow = Self.fixedNow
        let store = Store(defaults: defaults, keychain: keychain, now: { fixedNow })
        let dest = WebhookDestination(label: "Raced", format: .json, isEnabled: true)

        let saveTask = Task { @MainActor in
            await store.saveWebhookDestination(dest, rawURL: "https://example.com/raced-hook")
        }
        await fulfillment(of: [enteredSave], timeout: 5)

        let removeStarted = expectation(description: "remove started while save in flight")
        let removeTask = Task { @MainActor in
            removeStarted.fulfill()
            await store.removeWebhookDestination(id: dest.id)
        }
        await fulfillment(of: [removeStarted], timeout: 5)
        releaseSave.signal()

        let saveError = await saveTask.value
        await removeTask.value

        XCTAssertNil(saveError)
        XCTAssertFalse(store.quotaSettings.webhookDestinations.contains { $0.id == dest.id })
        XCTAssertFalse(store.hasWebhookURL(for: dest.id))
        XCTAssertEqual(keychain.mainThreadCalls, 0)
        XCTAssertNil(keychain.readKey(account: dest.keychainAccount))
    }

    private func makeClient(
        onRequest: @escaping @Sendable (String) async -> Void
    ) -> QuotaWebhookDeliveryClient {
        let now = Self.fixedNow
        return QuotaWebhookDeliveryClient(
            clock: { now },
            requestHandler: { request in
                let url = try XCTUnwrap(request.url)
                await onRequest(url.absoluteString)
                let resp = try XCTUnwrap(
                    HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
                )
                return (Data(), resp)
            }
        )
    }
}

extension WebhookKeychainCoordinatorTests {
    func testImportWhileSaveInFlightDoesNotResurrectDestinationOrLeaveSecret() async throws {
        let suiteName = "ZMeterWebhookBG.SaveImportRace.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let keychain = WebhookBackgroundKeychainDouble()
        let enteredSave = expectation(description: "save entered background keychain write")
        let releaseSave = DispatchSemaphore(value: 0)
        keychain.onSave = { _ in
            keychain.onSave = nil
            enteredSave.fulfill()
            releaseSave.wait()
        }

        let fixedNow = Self.fixedNow
        let store = Store(defaults: defaults, keychain: keychain, now: { fixedNow })
        let dest = WebhookDestination(label: "RacedImport", format: .json, isEnabled: true)

        let saveTask = Task { @MainActor in
            await store.saveWebhookDestination(dest, rawURL: "https://example.com/raced-import")
        }
        await fulfillment(of: [enteredSave], timeout: 5)

        let tempFile = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-empty-import-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempFile) }
        let emptyBundle = PortablePreferencesBundle(quotaSettings: QuotaDisplaySettings(), subscriptions: [:])
        try PortablePreferencesStore.encode(emptyBundle).write(to: tempFile, options: .atomic)
        _ = store.importPortablePreferences(from: tempFile)

        releaseSave.signal()
        let saveError = await saveTask.value

        XCTAssertNil(saveError)
        XCTAssertFalse(store.quotaSettings.webhookDestinations.contains { $0.id == dest.id })
        XCTAssertFalse(store.hasWebhookURL(for: dest.id))
        XCTAssertEqual(keychain.mainThreadCalls, 0)
        XCTAssertNil(keychain.readKey(account: dest.keychainAccount))
    }
}
