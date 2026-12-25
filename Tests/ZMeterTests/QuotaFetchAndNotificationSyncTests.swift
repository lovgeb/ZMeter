import AppKit
import Foundation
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
    private func waitUntil(timeout: TimeInterval = 2.0, condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    @MainActor
    func testSaveAndTestAPIKeyReportsFalseOnKeychainFailureAndTrueOnSuccess() async throws {
        let keychain = MockAPIKeyStore(saveResult: false)
        let store = try makeStore(keychain: keychain) { argv, _, _, _ in
            if argv.contains("usage") {
                return Self.zaiUsageJSON(sessionRemaining: 88.0)
            }
            return Data()
        }

        let failedSaveResult = await store.saveAndTestAPIKey("sk-failed-key")
        XCTAssertFalse(failedSaveResult)
        XCTAssertEqual(store.quotaStatusNotice?.kind, .error)
        XCTAssertEqual(store.quotaStatusNotice?.message, L("Failed to save API key to Keychain"))
        XCTAssertFalse(store.isTestingAPIKey)

        keychain.setSaveResult(true)
        let succeededSaveResult = await store.saveAndTestAPIKey("sk-good-key")
        XCTAssertTrue(succeededSaveResult)

        await waitUntil { !store.isTestingAPIKey }
        XCTAssertFalse(store.isTestingAPIKey)
        XCTAssertEqual(store.quotaStatusNotice?.kind, .success)
        XCTAssertEqual(store.quotas.first?.sessionRemainingPercent, 88.0)
    }

    @MainActor
    func testSaveAndTestExtensionSecretReportsOutcomeAndCoordinatesQuotaFetchGeneration() async throws {
        let keychain = MockAPIKeyStore(saveResult: false)
        let callCounter = AtomicCounter()
        let firstStarted = DispatchSemaphore(value: 0)
        let releaseFirst = DispatchSemaphore(value: 0)
        let secondStarted = DispatchSemaphore(value: 0)
        let releaseSecond = DispatchSemaphore(value: 0)
        defer {
            releaseFirst.signal()
            releaseSecond.signal()
        }

        let store = try makeStore(keychain: keychain) { argv, _, _, _ in
            guard argv.contains("usage") else { return Data() }
            let index = callCounter.increment()
            if index == 1 {
                firstStarted.signal()
                _ = releaseFirst.wait(timeout: .now() + 5)
                return Self.zaiUsageJSON(sessionRemaining: 19.0)
            }
            secondStarted.signal()
            _ = releaseSecond.wait(timeout: .now() + 5)
            return Self.zaiUsageJSON(sessionRemaining: 91.0)
        }

        let failedSave = await store.saveAndTestExtensionSecret("ext-bad", extensionID: "demo", secretID: "api_key")
        XCTAssertFalse(failedSave)
        XCTAssertEqual(store.extensionStatusNotices["demo"]?.kind, .error)
        XCTAssertFalse(store.isTestingAPIKey)

        store.maybeFetchQuota(force: true)
        XCTAssertEqual(firstStarted.wait(timeout: .now() + 2), .success)

        keychain.setSaveResult(true)
        let succeededSave = await store.saveAndTestExtensionSecret(
            "ext-good",
            extensionID: "demo",
            secretID: "api_key"
        )
        XCTAssertTrue(succeededSave)
        XCTAssertTrue(store.isTestingAPIKey)
        XCTAssertTrue(store.hasKeychainExtensionSecret(extensionID: "demo", secretID: "api_key"))

        releaseFirst.signal()
        XCTAssertEqual(secondStarted.wait(timeout: .now() + 2), .success)

        var drainedMain = false
        DispatchQueue.main.async { drainedMain = true }
        await waitUntil { drainedMain }
        XCTAssertTrue(store.quotas.isEmpty)
        XCTAssertTrue(store.isTestingAPIKey)

        releaseSecond.signal()
        await waitUntil { !store.isTestingAPIKey }
        XCTAssertEqual(store.quotas.first?.sessionRemainingPercent, 91.0)
    }

    @MainActor
    func testSaveAndTestAPIKeyDiscardsStaleBackgroundQuotaCallback() async throws {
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

        let savedResult = await store.saveAndTestAPIKey("sk-fresh-key")
        XCTAssertTrue(savedResult)
        XCTAssertTrue(store.isTestingAPIKey)

        releaseFirst.signal()
        XCTAssertEqual(secondStarted.wait(timeout: .now() + 2), .success)

        var drainedMain = false
        DispatchQueue.main.async { drainedMain = true }
        await waitUntil { drainedMain }
        XCTAssertTrue(store.quotas.isEmpty)
        XCTAssertTrue(store.isTestingAPIKey)
        XCTAssertNil(store.quotaStatusNotice)

        releaseSecond.signal()
        await waitUntil { !store.isTestingAPIKey }
        XCTAssertEqual(store.quotas.first?.sessionRemainingPercent, 94.0)
        XCTAssertEqual(store.quotaStatusNotice?.kind, .success)
    }

    @MainActor
    func testMaybeFetchQuotaSkipsWhileTestingAPIKey() async throws {
        let callCounter = AtomicCounter()
        let releaseTest = DispatchSemaphore(value: 0)
        defer { releaseTest.signal() }

        let store = try makeStore { argv, _, _, _ in
            guard argv.contains("usage") else { return Data() }
            _ = callCounter.increment()
            _ = releaseTest.wait(timeout: .now() + 5)
            return Self.zaiUsageJSON(sessionRemaining: 77.0)
        }

        let savedResult = await store.saveAndTestAPIKey("sk-active-test")
        await waitUntil { callCounter.current() == 1 }
        XCTAssertEqual(callCounter.current(), 1)
        XCTAssertTrue(savedResult)

        store.maybeFetchQuota(force: true)
        XCTAssertEqual(callCounter.current(), 1)

        releaseTest.signal()
        await waitUntil { !store.isTestingAPIKey }
        XCTAssertEqual(store.quotas.first?.sessionRemainingPercent, 77.0)
    }

    @MainActor
    func testInflightBackgroundPollDoesNotOverwriteKeychainFailureNotice() async throws {
        let keychain = MockAPIKeyStore(saveResult: false)
        let pollStarted = DispatchSemaphore(value: 0)
        let releasePoll = DispatchSemaphore(value: 0)
        defer { releasePoll.signal() }

        let store = try makeStore(keychain: keychain) { argv, _, _, _ in
            guard argv.contains("usage") else { return Data() }
            pollStarted.signal()
            _ = releasePoll.wait(timeout: .now() + 5)
            return Self.zaiUsageJSON(sessionRemaining: 65.0)
        }

        store.maybeFetchQuota(force: true)
        XCTAssertEqual(pollStarted.wait(timeout: .now() + 2), .success)

        let savedResult = await store.saveAndTestAPIKey("sk-keychain-denied")
        XCTAssertFalse(savedResult)
        XCTAssertFalse(store.isTestingAPIKey)
        XCTAssertEqual(store.quotaStatusNotice?.kind, .error)
        XCTAssertEqual(store.quotaStatusNotice?.message, L("Failed to save API key to Keychain"))

        releasePoll.signal()
        await waitUntil { store.quotas.first?.sessionRemainingPercent == 65.0 }

        XCTAssertEqual(store.quotaStatusNotice?.kind, .error)
        XCTAssertEqual(store.quotaStatusNotice?.message, L("Failed to save API key to Keychain"))
    }
}
