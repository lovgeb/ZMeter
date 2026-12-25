import AppKit
import Foundation
import UserNotifications
import XCTest
@testable import ZMeter
@testable import ZMeterCore
import ZMeterShared

private final class NotificationSyncCounter: @unchecked Sendable {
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

private final class NotificationSyncAuthBox: @unchecked Sendable {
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

@MainActor
final class NotificationSyncTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "ZMeterNotificationSyncTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func makeStore(notificationManager: QuotaNotificationManager) throws -> Store {
        let dir = try makeTempDir()
        let suiteName = "ZMeterTests.NotificationSync.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }

        let service = TokscaleService(
            userDefaults: defaults,
            tokscaleCandidatePaths: ["/mock/tokscale"],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            environmentProvider: { [:] },
            shellWhichProvider: { _ in nil },
            isExecutableFile: { $0 == "/mock/tokscale" },
            commandRunner: { _, _, _, _ in Data() }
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

    private func waitUntil(timeout: TimeInterval = 2.0, condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
    }

    func testSettingsWindowAndLifecycleEventsRefreshNotificationAuthStatus() throws {
        _ = NSApplication.shared
        let authBox = NotificationSyncAuthBox(.denied)
        let manager = QuotaNotificationManager(
            initialAuthStatus: .denied,
            isAppBundle: { true },
            fetchAuthStatus: { completion in
                completion(authBox.get())
            },
            registerSystemDelegate: { _ in }
        )
        let store = try makeStore(notificationManager: manager)
        let settingsController = SettingsWindowController(store: store)
        let delegate = AppDelegate(store: store)
        XCTAssertEqual(store.notificationAuthStatus, .denied)

        authBox.set(.authorized)
        settingsController.show(tab: .alerts)
        waitUntil { store.notificationAuthStatus == .authorized }
        XCTAssertEqual(store.notificationAuthStatus, .authorized)

        authBox.set(.denied)
        settingsController.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        waitUntil { store.notificationAuthStatus == .denied }
        XCTAssertEqual(store.notificationAuthStatus, .denied)
        settingsController.close()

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
            let enqueued = NotificationSyncCounter()
            let manager = QuotaNotificationManager(
                initialAuthStatus: status,
                isAppBundle: { true },
                enqueueRequest: { _, completion in
                    _ = enqueued.increment()
                    completion(nil)
                },
                registerSystemDelegate: { _ in }
            )
            manager.deliver(event)
            XCTAssertEqual(enqueued.current(), 0, "Expected no notification enqueue for status \(status)")
        }

        let enqueued = NotificationSyncCounter()
        let authorizedManager = QuotaNotificationManager(
            initialAuthStatus: .authorized,
            isAppBundle: { true },
            enqueueRequest: { _, completion in
                _ = enqueued.increment()
                completion(nil)
            },
            registerSystemDelegate: { _ in }
        )
        authorizedManager.deliver(event)
        XCTAssertEqual(enqueued.current(), 1)
    }

    func testPostNotificationLogsDeliveryErrorsAndSurfacesTestFailureInline() throws {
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
            fetchAuthStatus: { completion in
                completion(.authorized)
            },
            enqueueRequest: { _, completion in
                let error = NSError(
                    domain: "ZMeterNotificationTest",
                    code: 42,
                    userInfo: [NSLocalizedDescriptionKey: "delivery rejected"]
                )
                completion(error)
            },
            registerSystemDelegate: { _ in }
        )
        let store = try makeStore(notificationManager: manager)

        manager.deliver(event)

        let lines = logger.recentLines(maxLines: 10)
        XCTAssertEqual(lines.count, 1)
        let line = try XCTUnwrap(lines.first)
        XCTAssertTrue(line.contains("\"category\":\"notifications\""))
        XCTAssertTrue(line.contains("\"level\":\"error\""))
        XCTAssertTrue(line.contains("delivery rejected"))

        store.sendTestQuotaNotification()
        waitUntil { store.testNotificationNotice != nil }
        XCTAssertEqual(store.testNotificationNotice?.kind, .error)
        XCTAssertTrue(store.testNotificationNotice?.message.contains("delivery rejected") == true)
    }
}
