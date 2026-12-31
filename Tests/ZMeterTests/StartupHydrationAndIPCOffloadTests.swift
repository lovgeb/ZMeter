import Foundation
import ServiceManagement
import XCTest
@testable import ZMeter
@testable import ZMeterCore

private final class ThreadTrackingLaunchAtLoginManager: LaunchAtLoginManaging, @unchecked Sendable {
    private let lock = NSLock()
    private var storedStatus: SMAppService.Status
    private var mainThreadStatusCalls = 0
    private var totalStatusCalls = 0
    private let onStatusRead: (@Sendable () -> Void)?

    var status: SMAppService.Status {
        if Thread.isMainThread { lock.withLock { mainThreadStatusCalls += 1 } }
        lock.withLock { totalStatusCalls += 1 }
        onStatusRead?()
        return lock.withLock { storedStatus }
    }

    init(status: SMAppService.Status = .enabled, onStatusRead: (@Sendable () -> Void)? = nil) {
        storedStatus = status
        self.onStatusRead = onStatusRead
    }

    func setStatus(_ next: SMAppService.Status) { lock.withLock { storedStatus = next } }
    func register() throws { setStatus(.enabled) }
    func unregister() throws { setStatus(.notRegistered) }
    func openSystemSettingsLoginItems() {}
    func statusReadCounts() -> (mainThread: Int, total: Int) {
        lock.withLock { (mainThreadStatusCalls, totalStatusCalls) }
    }
}

private final class ThreadCallTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var mainThreadCount = 0
    private var totalCount = 0

    func record() {
        let onMain = Thread.isMainThread
        lock.withLock {
            if onMain { mainThreadCount += 1 }
            totalCount += 1
        }
    }

    func counts() -> (mainThread: Int, total: Int) {
        lock.withLock { (mainThreadCount, totalCount) }
    }
}

private struct OffloadTrackers: Sendable {
    let pricingRead = ThreadCallTracker()
    let pricingPrepare = ThreadCallTracker()
    let quotaRead = ThreadCallTracker()
    let appDirStat = ThreadCallTracker()
    let ompStat = ThreadCallTracker()
    var all: [ThreadCallTracker] { [pricingRead, pricingPrepare, quotaRead, appDirStat, ompStat] }
}

final class StartupHydrationAndIPCOffloadTests: XCTestCase {
    @MainActor
    func testStartupRefreshAndCustomPricingPerformZeroMainThreadIOOrIPC() async throws {
        let dir = try makeTempDirectory()
        let pricingDir = dir.appending(component: "pricing", directoryHint: .isDirectory)
        let pricingFile = pricingDir.appending(component: LocalPricingResolver.fileName, directoryHint: .notDirectory)
        let trackers = OffloadTrackers()
        let loginManager = ThreadTrackingLaunchAtLoginManager(status: .enabled)
        let (store, seededInventory) = try makeTrackedStore(
            dir: dir, pricingDir: pricingDir, pricingFile: pricingFile,
            loginManager: loginManager, trackers: trackers
        )

        var openedURLs: [URL] = []
        store.customPricingFilePreparer = { fileURL, directoryURL in
            trackers.pricingPrepare.record()
            return Store.defaultPrepareCustomPricingFile(fileURL: fileURL, directoryURL: directoryURL)
        }
        store.customPricingFileOpener = { url in
            XCTAssertTrue(Thread.isMainThread)
            openedURLs.append(url)
            return true
        }

        try await waitUntil {
            loginManager.statusReadCounts().total >= 1
                && trackers.pricingRead.counts().total >= 1
                && trackers.quotaRead.counts().total >= 1
                && store.launchAtLoginState == .enabled
        }
        XCTAssertEqual(store.launchAtLoginState, .enabled)

        store.refreshLaunchAtLoginStatus()
        store.applyInstalledAgentInventory(seededInventory)
        store.refreshInstalledAgentsIfNeeded(force: false)
        store.refreshOmpIfNeeded()
        store.reloadCustomPricing()
        store.openCustomPricingFile()

        try await waitUntil {
            loginManager.statusReadCounts().total >= 2
                && trackers.appDirStat.counts().total >= 1
                && trackers.ompStat.counts().total >= 1
                && trackers.pricingPrepare.counts().total >= 1
                && openedURLs == [pricingFile]
                && store.localPricingResolver.overlayStatus.isActive
        }

        XCTAssertEqual(loginManager.statusReadCounts().mainThread, 0)
        for tracker in trackers.all {
            XCTAssertEqual(tracker.counts().mainThread, 0)
        }
    }

    @MainActor
    func testEarlyQuotaRecordBeforeHydrationFinishesRetainsPersistedAndNewSamples() async throws {
        let dir = try makeTempDirectory()
        let defaults = try makeIsolatedDefaults()
        let historyFile = dir.appending(component: "quota-history.json", directoryHint: .notDirectory)

        let base = Date(timeIntervalSince1970: 1_760_000_000)
        let reset = base.addingTimeInterval(14400)
        var persisted = QuotaHistorySnapshot(updatedAt: base)
        persisted.record(quotas: [makeQuota(sessionRemaining: 92.0, sessionResetsAt: reset)], at: base)
        let seedStore = QuotaHistoryStore(historyURL: historyFile)
        try seedStore.write(persisted)

        let loadStarted = DispatchSemaphore(value: 0)
        let allowLoadToFinish = DispatchSemaphore(value: 0)
        let blockedHistoryStore = QuotaHistoryStore(historyURL: historyFile, readObserver: {
            loadStarted.signal()
            _ = allowLoadToFinish.wait(timeout: .now() + 5)
        })
        let store = Store(
            service: makeService(defaults: defaults),
            defaults: defaults,
            snapshotCache: SnapshotCache(cacheURL: dir.appending(component: "snap.json")),
            quotaHistoryStore: blockedHistoryStore
        )

        XCTAssertEqual(loadStarted.wait(timeout: .now() + 5), .success)
        store.recordQuotaHistory(
            for: [makeQuota(sessionRemaining: 74.0, sessionResetsAt: reset)],
            at: base.addingTimeInterval(600)
        )
        XCTAssertEqual(
            store.quotaHistorySeries(providerKey: "claude", window: .session)?.activeSamples.map(\.remainingPercent),
            [74.0]
        )

        allowLoadToFinish.signal()
        try await waitUntil {
            store.quotaHistorySeries(providerKey: "claude", window: .session)?.activeSamples.count == 2
        }

        let merged = store.quotaHistorySeries(providerKey: "claude", window: .session)?.activeSamples ?? []
        XCTAssertEqual(merged.map(\.remainingPercent), [92.0, 74.0])
        blockedHistoryStore.flush()
        XCTAssertEqual(
            seedStore.load().series(for: "claude", window: .session)?.activeSamples.map(\.remainingPercent),
            [92.0, 74.0]
        )
    }

    @MainActor
    func testUserPricingAndLaunchAtLoginMutationsWinOverInFlightStartupHydration() async throws {
        let dir = try makeTempDirectory()
        let defaults = try makeIsolatedDefaults()
        let pricingDir = dir.appending(component: "pricing", directoryHint: .isDirectory)
        let pricingFile = pricingDir.appending(component: LocalPricingResolver.fileName, directoryHint: .notDirectory)

        let pricingGate = (started: DispatchSemaphore(value: 0), release: DispatchSemaphore(value: 0))
        let loginGate = (started: DispatchSemaphore(value: 0), release: DispatchSemaphore(value: 0))
        let pricingCounter = ThreadCallTracker()
        let loginCounter = ThreadCallTracker()
        let loginManager = ThreadTrackingLaunchAtLoginManager(status: .enabled) {
            loginCounter.record()
            if loginCounter.counts().total == 1 {
                loginGate.started.signal()
                _ = loginGate.release.wait(timeout: .now() + 5)
            }
        }
        let store = Store(
            service: makeService(defaults: defaults),
            defaults: defaults,
            snapshotCache: SnapshotCache(cacheURL: dir.appending(component: "snap.json")),
            quotaHistoryStore: QuotaHistoryStore(historyURL: dir.appending(component: "quota-history.json")),
            launchAtLoginManager: loginManager,
            customPricingFileURL: pricingFile,
            customPricingDirectoryURL: pricingDir,
            customPricingLoader: { _, _, autoZero in
                pricingCounter.record()
                if pricingCounter.counts().total == 1 {
                    pricingGate.started.signal()
                    _ = pricingGate.release.wait(timeout: .now() + 5)
                }
                return LocalPricingResolver(
                    customRates: ["ollama/qwen3": TokenPricingRate(inputPerMillionUSD: 1.5, outputPerMillionUSD: 2.0)],
                    autoPriceLocalModels: autoZero,
                    overlayStatus: .loaded(count: 1, skippedCount: 0)
                )
            }
        )

        XCTAssertEqual(pricingGate.started.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(loginGate.started.wait(timeout: .now() + 5), .success)

        store.setAutoPriceLocalModels(false)
        store.toggleLaunchAtLogin()
        pricingGate.release.signal()
        loginGate.release.signal()

        try await waitUntil {
            pricingCounter.counts().total >= 2
                && store.localPricingResolver.overlayStatus == .loaded(count: 1, skippedCount: 0)
        }
        try await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertFalse(store.autoPriceLocalModels)
        XCTAssertEqual(store.launchAtLoginState, .disabled)
    }

    @MainActor
    func testStoreInitLatencyDoesNotScaleWithMaxSizedPricingAndQuotaHistoryFiles() throws {
        let dir = try makeTempDirectory()
        let emptyPricingDir = dir.appending(component: "empty-pricing", directoryHint: .isDirectory)
        let largePricingDir = dir.appending(component: "large-pricing", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: emptyPricingDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: largePricingDir, withIntermediateDirectories: true)

        let emptyPricingFile = emptyPricingDir.appending(component: LocalPricingResolver.fileName)
        let largePricingFile = largePricingDir.appending(component: LocalPricingResolver.fileName)
        let emptyHistoryFile = dir.appending(component: "empty-history.json")
        let largeHistoryFile = dir.appending(component: "large-history.json")

        try writeLargeCustomPricingFile(at: largePricingFile)
        try writeLargeQuotaHistoryFile(at: largeHistoryFile)

        let emptyElapsedMs = try measureStoreInitMs(
            dir: dir, cacheName: "snap-empty.json", historyFile: emptyHistoryFile,
            pricingDir: emptyPricingDir, pricingFile: emptyPricingFile
        )
        let largeElapsedMs = try measureStoreInitMs(
            dir: dir, cacheName: "snap-large.json", historyFile: largeHistoryFile,
            pricingDir: largePricingDir, pricingFile: largePricingFile
        )

        XCTAssertLessThan(largeElapsedMs, max(emptyElapsedMs * 3.0 + 50.0, 100.0))
    }
}

private extension StartupHydrationAndIPCOffloadTests {
    @MainActor
    private func makeTrackedStore(
        dir: URL,
        pricingDir: URL,
        pricingFile: URL,
        loginManager: ThreadTrackingLaunchAtLoginManager,
        trackers: OffloadTrackers
    ) throws -> (Store, InstalledAgentInventory) {
        let defaults = try makeIsolatedDefaults()
        let appsDir = dir.appending(component: "Applications", directoryHint: .isDirectory)
        let ompRoot = dir.appending(component: "omp-sessions", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: appsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: ompRoot, withIntermediateDirectories: true)

        let detector = InstalledAgentDetector(
            appDirs: [appsDir], extraPathDirs: [], extensionDirs: [],
            useLoginShellPATH: false, useLaunchServices: false
        )
        let seededInventory = detector.scanSync()
        detector.onDirectoryStat = { _ in trackers.appDirStat.record() }

        let store = Store(
            service: makeService(defaults: defaults),
            defaults: defaults,
            installedAgentDetector: detector,
            ompReader: OmpReader(sessionRoot: ompRoot) { _ in trackers.ompStat.record() },
            snapshotCache: SnapshotCache(cacheURL: dir.appending(component: "snap.json")),
            quotaHistoryStore: QuotaHistoryStore(
                historyURL: dir.appending(component: "quota-history.json"),
                readObserver: { trackers.quotaRead.record() }
            ),
            launchAtLoginManager: loginManager,
            customPricingFileURL: pricingFile,
            customPricingDirectoryURL: pricingDir,
            customPricingLoader: { fileURL, directoryURL, autoZero in
                trackers.pricingRead.record()
                return LocalPricingResolver.load(
                    from: fileURL, allowedDirectory: directoryURL, autoPriceLocalModels: autoZero
                )
            }
        )
        return (store, seededInventory)
    }

    func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-offload-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func makeIsolatedDefaults() throws -> UserDefaults {
        let suite = "ZMeterTests.StartupOffload.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    func makeService(defaults: UserDefaults) -> TokscaleService {
        TokscaleService(
            keychain: InMemoryProfileKeyStore(), userDefaults: defaults,
            tokscaleCandidatePaths: [], ompCandidatePaths: [], agyCandidatePaths: [],
            environmentProvider: { [:] }, shellWhichProvider: { _ in nil }
        )
    }

    func makeQuota(sessionRemaining: Double, sessionResetsAt: Date) -> ProviderQuota {
        ProviderQuota(
            provider: "Claude", canonicalKey: "claude", plan: "Pro",
            sessionRemainingPercent: sessionRemaining, sessionResetsAt: sessionResetsAt,
            weeklyRemainingPercent: nil, weeklyResetsAt: nil,
            metrics: [QuotaMetricItem(
                label: "5h", remainingPercent: sessionRemaining, remainingLabel: nil,
                resetsAt: sessionResetsAt, windowDuration: QuotaWindowDuration.session
            )]
        )
    }

    @MainActor
    func waitUntil(timeoutSeconds: TimeInterval = 5, condition: @escaping @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while !condition(), Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(condition())
    }

    func writeLargeCustomPricingFile(at fileURL: URL) throws {
        let entries = (0 ..< 9000).map { idx in
            "\"provider-\(idx % 50)/model-\(idx)\":{\"input\":1.5,\"output\":4.5,\"cacheRead\":0.1,\"cacheWrite\":0.5}"
        }
        let data = Data("{\(entries.joined(separator: ","))}".utf8)
        XCTAssertGreaterThan(data.count, 500 * 1024)
        XCTAssertLessThan(data.count, LocalPricingResolver.maxCustomPricingBytes)
        try data.write(to: fileURL, options: .atomic)
    }

    func writeLargeQuotaHistoryFile(at fileURL: URL) throws {
        let base = Date(timeIntervalSince1970: 1_760_000_000)
        var seriesMap: [String: QuotaWindowSeries] = [:]
        for providerIdx in 0 ..< 80 {
            let samples = (0 ..< 240).map { sampleIdx in
                QuotaHistorySample(
                    capturedAt: base.addingTimeInterval(TimeInterval(sampleIdx * 300)),
                    remainingPercent: Double(max(0, 100 - (sampleIdx % 100))),
                    resetsAt: base.addingTimeInterval(86400),
                    windowDuration: QuotaWindowDuration.session
                )
            }
            let cycle = QuotaHistoryCycle(
                startedAt: base, resetsAt: base.addingTimeInterval(86400),
                windowDuration: QuotaWindowDuration.session, samples: samples,
                lastCapturedAt: samples.last?.capturedAt ?? base
            )
            seriesMap["provider-\(providerIdx):session"] = QuotaWindowSeries(activeCycle: cycle)
        }
        let data = try QuotaHistoryStore.makeEncoder().encode(
            QuotaHistorySnapshot(updatedAt: base, series: seriesMap)
        )
        XCTAssertGreaterThan(data.count, 2 * 1024 * 1024)
        XCTAssertLessThan(data.count, QuotaHistoryStore.maxHistoryBytes)
        try data.write(to: fileURL, options: .atomic)
    }

    @MainActor
    func measureStoreInitMs(
        dir: URL, cacheName: String, historyFile: URL, pricingDir: URL, pricingFile: URL
    ) throws -> Double {
        let defaults = try makeIsolatedDefaults()
        let start = CFAbsoluteTimeGetCurrent()
        _ = Store(
            service: makeService(defaults: defaults),
            defaults: defaults,
            snapshotCache: SnapshotCache(cacheURL: dir.appending(component: cacheName)),
            quotaHistoryStore: QuotaHistoryStore(historyURL: historyFile),
            launchAtLoginManager: ThreadTrackingLaunchAtLoginManager(status: .notRegistered),
            customPricingFileURL: pricingFile,
            customPricingDirectoryURL: pricingDir
        )
        return (CFAbsoluteTimeGetCurrent() - start) * 1000
    }
}
