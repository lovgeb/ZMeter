import AppKit
import Foundation
import UserNotifications
import XCTest
@testable import ZMeter
@testable import ZMeterCore
import ZMeterShared

private final class MockAPIKeyStore: APIKeyStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var storedKey: String?
    private var saveResult: Bool

    init(saveResult: Bool = true) {
        self.saveResult = saveResult
    }

    func setSaveResult(_ value: Bool) {
        lock.withLock { saveResult = value }
    }

    func readKey(account _: String) -> String? {
        lock.withLock { storedKey }
    }

    func saveKey(_ value: String, account _: String) -> Bool {
        lock.withLock {
            guard saveResult else { return false }
            storedKey = value
            return true
        }
    }

    func deleteKey(account _: String) -> Bool {
        lock.withLock {
            storedKey = nil
            return true
        }
    }
}

private final class AtomicCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func increment() -> Int {
        lock.withLock {
            value += 1
            return value
        }
    }

    func current() -> Int {
        lock.withLock { value }
    }
}

private final class MutableAuthStatusBox: @unchecked Sendable {
    private let lock = NSLock()
    private var status: QuotaNotificationAuthStatus

    init(_ initial: QuotaNotificationAuthStatus) {
        status = initial
    }

    func get() -> QuotaNotificationAuthStatus {
        lock.withLock { status }
    }

    func set(_ next: QuotaNotificationAuthStatus) {
        lock.withLock { status = next }
    }
}

final class QuotaFetchAndNotificationSyncTests: XCTestCase {
    private static func zaiUsageJSON(sessionRemaining: Double) -> Data {
        let json = """
        [
          {
            "provider": "Z.ai",
            "plan": "GLM Coding Max",
            "metrics": [
              {"label": "Session", "remaining_percent": \(sessionRemaining), "remaining_label": null, "resets_at": null}
            ]
          }
        ]
        """
        return Data(json.utf8)
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "ZMeterQuotaSyncTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    @MainActor
    private func makeStore(
        keychain: APIKeyStoring = MockAPIKeyStore(),
        notificationManager: QuotaNotificationManager? = nil,
        commandRunner: @escaping ([String], [String: String], TimeInterval, String) throws -> Data
    ) throws -> Store {
        let dir = try makeTempDir()
        let suiteName = "ZMeterTests.QuotaSync.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }

        let service = TokscaleService(
            keychain: keychain,
            userDefaults: defaults,
            tokscaleCandidatePaths: ["/mock/tokscale"],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            environmentProvider: { [:] },
            shellWhichProvider: { _ in nil },
            isExecutableFile: { $0 == "/mock/tokscale" },
            commandRunner: commandRunner
        )
        let snapshotCache = SnapshotCache(
            cacheURL: dir.appending(component: "snapshot.json", directoryHint: .notDirectory)
        )
        let quotaHistoryStore = QuotaHistoryStore(
            historyURL: dir.appending(component: "quota-history.json", directoryHint: .notDirectory)
        )
        let widgetSnapshotStore = WidgetSnapshotStore(
            fileURL: dir.appending(component: "widget-snapshot.json", directoryHint: .notDirectory)
        )
        let widgetReloader = DebouncedWidgetReloader(debounceInterval: 0) {}
        return Store(
            service: service,
            defaults: defaults,
            snapshotCache: snapshotCache,
            quotaHistoryStore: quotaHistoryStore,
            widgetSnapshotStore: widgetSnapshotStore,
            widgetReloader: widgetReloader,
            notificationManager: notificationManager
        )
    }

    @MainActor
    private func waitUntil(timeout: TimeInterval = 2.0, condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
    }

    @MainActor
    func testSaveAndTestAPIKeyReportsFalseOnKeychainFailureAndTrueOnSuccess() throws {
        let keychain = MockAPIKeyStore(saveResult: false)
        let store = try makeStore(keychain: keychain) { argv, _, _, _ in
            if argv.contains("usage") {
                return Self.zaiUsageJSON(sessionRemaining: 88.0)
            }
            return Data()
        }

        var failedSaveResult: Bool?
        store.saveAndTestAPIKey("sk-failed-key") { saved in
            failedSaveResult = saved
        }
        waitUntil { failedSaveResult != nil && !store.isTestingAPIKey }
        XCTAssertEqual(failedSaveResult, false)
        XCTAssertEqual(store.quotaStatusNotice?.kind, .error)
        XCTAssertEqual(store.quotaStatusNotice?.message, L("Failed to save API key to Keychain"))
        XCTAssertFalse(store.isTestingAPIKey)

        keychain.setSaveResult(true)
        var succeededSaveResult: Bool?
        store.saveAndTestAPIKey("sk-good-key") { saved in
            succeededSaveResult = saved
        }
        XCTAssertTrue(store.isTestingAPIKey)

        waitUntil { succeededSaveResult != nil && !store.isTestingAPIKey }
        XCTAssertEqual(succeededSaveResult, true)
        XCTAssertFalse(store.isTestingAPIKey)
        XCTAssertEqual(store.quotaStatusNotice?.kind, .success)
        XCTAssertEqual(store.quotas.first?.sessionRemainingPercent, 88.0)
    }

    @MainActor
    func testSaveAndTestAPIKeyDiscardsStaleBackgroundQuotaCallback() throws {
        let callCounter = AtomicCounter()
        let firstStarted = DispatchSemaphore(value: 0)
        let releaseFirst = DispatchSemaphore(value: 0)
        let secondStarted = DispatchSemaphore(value: 0)
        let releaseSecond = DispatchSemaphore(value: 0)
        defer {
            releaseFirst.signal()
            releaseSecond.signal()
        }

        let store = try makeStore { argv, _, _, _ in
            guard argv.contains("usage") else { return Data() }
            let index = callCounter.increment()
            if index == 1 {
                firstStarted.signal()
                _ = releaseFirst.wait(timeout: .now() + 5)
                return Self.zaiUsageJSON(sessionRemaining: 12.0)
            }
            secondStarted.signal()
            _ = releaseSecond.wait(timeout: .now() + 5)
            return Self.zaiUsageJSON(sessionRemaining: 94.0)
        }

        store.maybeFetchQuota(force: true)
        XCTAssertEqual(firstStarted.wait(timeout: .now() + 2), .success)

        var savedResult: Bool?
        store.saveAndTestAPIKey("sk-fresh-key") { savedResult = $0 }
        // `TokscaleService.quotaQueue` is serial, so wait for save + generation bump before releasing fetch #1.
        waitUntil { savedResult == true }
        XCTAssertEqual(savedResult, true)
        XCTAssertTrue(store.isTestingAPIKey)

        releaseFirst.signal()
        XCTAssertEqual(secondStarted.wait(timeout: .now() + 2), .success)

        var drainedMain = false
        DispatchQueue.main.async { drainedMain = true }
        waitUntil { drainedMain }
        XCTAssertTrue(store.quotas.isEmpty)
        XCTAssertTrue(store.isTestingAPIKey)
        XCTAssertNil(store.quotaStatusNotice)

        releaseSecond.signal()
        waitUntil { !store.isTestingAPIKey }
        XCTAssertEqual(store.quotas.first?.sessionRemainingPercent, 94.0)
        XCTAssertEqual(store.quotaStatusNotice?.kind, .success)
    }

    @MainActor
    func testMaybeFetchQuotaSkipsWhileTestingAPIKey() throws {
        let callCounter = AtomicCounter()
        let releaseTest = DispatchSemaphore(value: 0)

        let store = try makeStore { argv, _, _, _ in
            guard argv.contains("usage") else { return Data() }
            _ = callCounter.increment()
            _ = releaseTest.wait(timeout: .now() + 5)
            return Self.zaiUsageJSON(sessionRemaining: 77.0)
        }

        var savedResult: Bool?
        store.saveAndTestAPIKey("sk-active-test") { saved in
            savedResult = saved
        }
        waitUntil { callCounter.current() == 1 && savedResult == true }
        XCTAssertEqual(callCounter.current(), 1)
        XCTAssertEqual(savedResult, true)

        store.maybeFetchQuota(force: true)
        XCTAssertEqual(callCounter.current(), 1)

        releaseTest.signal()
        waitUntil { !store.isTestingAPIKey }
        XCTAssertEqual(store.quotas.first?.sessionRemainingPercent, 77.0)
    }

    @MainActor
    func testInflightBackgroundPollDoesNotOverwriteKeychainFailureNotice() throws {
        let keychain = MockAPIKeyStore(saveResult: false)
        let pollStarted = DispatchSemaphore(value: 0)
        let releasePoll = DispatchSemaphore(value: 0)

        let store = try makeStore(keychain: keychain) { argv, _, _, _ in
            guard argv.contains("usage") else { return Data() }
            pollStarted.signal()
            _ = releasePoll.wait(timeout: .now() + 5)
            return Self.zaiUsageJSON(sessionRemaining: 65.0)
        }

        store.maybeFetchQuota(force: true)
        XCTAssertEqual(pollStarted.wait(timeout: .now() + 2), .success)

        var savedResult: Bool?
        store.saveAndTestAPIKey("sk-keychain-denied") { saved in
            savedResult = saved
        }
        waitUntil { savedResult != nil && !store.isTestingAPIKey }
        XCTAssertEqual(savedResult, false)
        XCTAssertEqual(store.quotaStatusNotice?.kind, .error)
        XCTAssertEqual(store.quotaStatusNotice?.message, L("Failed to save API key to Keychain"))

        releasePoll.signal()
        waitUntil { store.quotas.first?.sessionRemainingPercent == 65.0 }

        XCTAssertEqual(store.quotaStatusNotice?.kind, .error)
        XCTAssertEqual(store.quotaStatusNotice?.message, L("Failed to save API key to Keychain"))
    }
}

@MainActor
extension QuotaFetchAndNotificationSyncTests {
    func testPopoverWillShowAndDidBecomeActiveRefreshNotificationAuthStatus() throws {
        let authBox = MutableAuthStatusBox(.denied)
        let manager = QuotaNotificationManager(
            initialAuthStatus: .denied,
            isAppBundle: { true },
            fetchAuthStatus: { completion in
                completion(authBox.get())
            }
        )
        let store = try makeStore(notificationManager: manager) { _, _, _, _ in Data() }
        let delegate = AppDelegate(store: store)
        XCTAssertEqual(store.notificationAuthStatus, .denied)

        authBox.set(.authorized)
        delegate.popoverWillShow(Notification(name: NSPopover.willShowNotification))
        waitUntil { store.notificationAuthStatus == .authorized }
        XCTAssertEqual(store.notificationAuthStatus, .authorized)

        store.installLifecycleObservers()
        authBox.set(.denied)
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        waitUntil { store.notificationAuthStatus == .denied }
        XCTAssertEqual(store.notificationAuthStatus, .denied)
    }

    func testDeliverSkipsUnauthorizedStatusesAndEnqueuesWhenAuthorized() {
        let event = QuotaAlertEvent(
            providerKey: "z.ai",
            providerName: "Z.ai",
            window: .session,
            kind: .low(remainingPercent: 12.0, thresholdPercent: 20, resetsAt: nil)
        )

        for status in [QuotaNotificationAuthStatus.denied, .notDetermined, .unavailable] {
            let enqueued = AtomicCounter()
            let manager = QuotaNotificationManager(
                initialAuthStatus: status,
                isAppBundle: { true },
                enqueueRequest: { _, completion in
                    _ = enqueued.increment()
                    completion(nil)
                }
            )
            manager.deliver(event)
            XCTAssertEqual(enqueued.current(), 0, "Expected no notification enqueue for status \(status)")
        }

        let enqueued = AtomicCounter()
        let authorizedManager = QuotaNotificationManager(
            initialAuthStatus: .authorized,
            isAppBundle: { true },
            enqueueRequest: { _, completion in
                _ = enqueued.increment()
                completion(nil)
            }
        )
        authorizedManager.deliver(event)
        XCTAssertEqual(enqueued.current(), 1)
    }

    func testPostNotificationLogsDeliveryErrorsWithoutDebugFlag() throws {
        let dir = try makeTempDir()
        let logURL = dir.appending(component: "zmeter.log", directoryHint: .notDirectory)
        let logger = ZMeterLogger(
            logURL: logURL,
            homePath: dir.path(percentEncoded: false)
        )
        let event = QuotaAlertEvent(
            providerKey: "z.ai",
            providerName: "Z.ai",
            window: .weekly,
            kind: .reset(remainingPercent: 100.0, resetsAt: nil)
        )
        let manager = QuotaNotificationManager(
            initialAuthStatus: .authorized,
            isAppBundle: { true },
            logger: logger,
            enqueueRequest: { _, completion in
                let error = NSError(
                    domain: "ZMeterNotificationTest",
                    code: 42,
                    userInfo: [NSLocalizedDescriptionKey: "delivery rejected"]
                )
                completion(error)
            }
        )

        manager.deliver(event)

        let lines = logger.recentLines(maxLines: 10)
        XCTAssertEqual(lines.count, 1)
        let line = try XCTUnwrap(lines.first)
        XCTAssertTrue(line.contains("\"category\":\"notifications\""))
        XCTAssertTrue(line.contains("\"level\":\"error\""))
        XCTAssertTrue(line.contains("delivery rejected"))
    }
}
