import AppKit
import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore
@testable import ZMeterShared

final class WidgetSnapshotTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "ZMeterWidgetTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func makeSampleQuota(now: Date) -> ProviderQuota {
        let sessionReset = now.addingTimeInterval(7200)
        let weeklyReset = now.addingTimeInterval(259_200)
        return ProviderQuota(
            provider: "Z.ai",
            canonicalKey: "z.ai",
            plan: "GLM Coding Plan",
            sessionRemainingPercent: 76.5,
            sessionResetsAt: sessionReset,
            sessionWindowDuration: QuotaWindowDuration.session,
            weeklyRemainingPercent: 54.0,
            weeklyResetsAt: weeklyReset,
            weeklyWindowDuration: QuotaWindowDuration.weekly,
            metrics: [
                QuotaMetricItem(
                    label: "5h",
                    remainingPercent: 76.5,
                    remainingLabel: nil,
                    resetsAt: sessionReset,
                    windowDuration: QuotaWindowDuration.session
                ),
                QuotaMetricItem(
                    label: "Weekly",
                    remainingPercent: 54.0,
                    remainingLabel: nil,
                    resetsAt: weeklyReset,
                    windowDuration: QuotaWindowDuration.weekly
                )
            ]
        )
    }

    private func makeSampleSnapshot(now: Date) -> WidgetSnapshot {
        let settings = QuotaDisplaySettings(
            statusBarStyle: .rings,
            ringStyle: .progressiveRainbow,
            providerStyles: ["z.ai": .bars],
            statusBarProviderKeys: ["z.ai", "google-one"],
            todayCardProviderKeys: ["copilot"],
            hasCustomized: true
        )
        return WidgetSnapshot(
            generatedAt: now,
            tokenTotals: WidgetTokenTotals(
                todayTokens: 42_800_000,
                weekTokens: 312_400_000,
                todayInputTokens: 9_200_000,
                todayOutputTokens: 2_600_000,
                todayCacheTokens: 31_000_000
            ),
            quotas: [makeSampleQuota(now: now)],
            displaySettings: settings,
            isQuotaStale: false,
            lastSuccessfulQuotaFetch: now,
            subscribedProviderKeys: ["zcode", "GLM"],
            providerTokenUsage: ["zcode": 120_000, "z.ai": 80000]
        )
    }

    func testWidgetSnapshotEncodeDecodeRoundTripAndNoSensitiveKeys() throws {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let snapshot = makeSampleSnapshot(now: now)

        let data = try WidgetSnapshotStore.makeEncoder().encode(snapshot)
        let decoded = try WidgetSnapshotStore.makeDecoder().decode(WidgetSnapshot.self, from: data)

        XCTAssertEqual(decoded, snapshot)
        XCTAssertEqual(decoded.schemaVersion, WidgetSnapshot.currentSchemaVersion)
        XCTAssertEqual(decoded.subscribedProviderKeys, ["z.ai"])
        XCTAssertEqual(decoded.providerTokenUsage, ["z.ai": 200_000])
        XCTAssertEqual(decoded.statusBarQuotaMode.items.count, 1)
        XCTAssertEqual(decoded.statusBarQuotaMode.items.first?.style, .bars)

        let jsonString = try XCTUnwrap(String(data: data, encoding: .utf8)).lowercased()
        XCTAssertFalse(jsonString.contains("apikey"))
        XCTAssertFalse(jsonString.contains("api_key"))
        XCTAssertFalse(jsonString.contains("oauth"))
        XCTAssertFalse(jsonString.contains("bearer"))
        XCTAssertFalse(jsonString.contains("password"))
    }

    func testWidgetSnapshotStoreAtomicWriteAndOverwriteLeavesNoTempFiles() throws {
        let dir = try makeTempDir()
        let fileURL = dir.appending(component: "widget-snapshot.json", directoryHint: .notDirectory)
        let store = WidgetSnapshotStore(fileURL: fileURL)

        let first = WidgetSnapshot(
            generatedAt: Date(timeIntervalSince1970: 1_760_000_000),
            tokenTotals: WidgetTokenTotals(todayTokens: 1000, weekTokens: 5000),
            quotas: [],
            displaySettings: .default
        )
        XCTAssertTrue(store.save(first))
        XCTAssertEqual(store.load(), first)

        let second = WidgetSnapshot(
            generatedAt: Date(timeIntervalSince1970: 1_760_000_600),
            tokenTotals: WidgetTokenTotals(todayTokens: 25000, weekTokens: 90000),
            quotas: WidgetSnapshot.placeholder(now: Date(timeIntervalSince1970: 1_760_000_600)).quotas,
            displaySettings: QuotaDisplaySettings(statusBarStyle: .bars, ringStyle: .monochrome)
        )
        XCTAssertTrue(store.save(second))
        XCTAssertEqual(store.load(), second)

        let entries = try FileManager.default.contentsOfDirectory(atPath: dir.path(percentEncoded: false))
        XCTAssertEqual(entries, ["widget-snapshot.json"])
    }

    func testWidgetSnapshotStoreGracefulFallbackOnMissingEmptyCorruptAndUnsupportedVersion() throws {
        let dir = try makeTempDir()
        let fileURL = dir.appending(component: "widget-snapshot.json", directoryHint: .notDirectory)
        let store = WidgetSnapshotStore(fileURL: fileURL)

        // Missing file
        XCTAssertNil(store.load())

        // Empty file
        try Data().write(to: fileURL)
        XCTAssertNil(store.load())

        // Corrupt JSON
        try Data("{not valid json".utf8).write(to: fileURL)
        XCTAssertNil(store.load())

        // Unsupported future schema version
        let futureSnapshot = WidgetSnapshot(
            schemaVersion: WidgetSnapshot.currentSchemaVersion + 99,
            generatedAt: Date(timeIntervalSince1970: 1_760_000_000),
            tokenTotals: nil,
            quotas: [],
            displaySettings: .default
        )
        let futureData = try WidgetSnapshotStore.makeEncoder().encode(futureSnapshot)
        try futureData.write(to: fileURL)
        XCTAssertNil(store.load())
    }

    func testWidgetDeepLinkConstructionAndParsing() throws {
        let dashboardURL = try XCTUnwrap(WidgetDeepLink.dashboardURL)
        let refreshURL = try XCTUnwrap(WidgetDeepLink.refreshURL)
        let silentRefreshURL = try XCTUnwrap(WidgetDeepLink.silentRefreshURL)
        let settingsURL = try XCTUnwrap(WidgetDeepLink.settingsURL)
        let providersSettingsURL = try XCTUnwrap(WidgetDeepLink.settingsURL(tab: .providers))
        let subsURL = try XCTUnwrap(WidgetDeepLink.subscriptionsURL())
        let subsYearURL = try XCTUnwrap(WidgetDeepLink.subscriptionsURL(year: 2026))

        XCTAssertEqual(dashboardURL.absoluteString, "zmeter://dashboard")
        XCTAssertEqual(refreshURL.absoluteString, "zmeter://refresh")
        XCTAssertEqual(silentRefreshURL.absoluteString, "zmeter://refresh")
        XCTAssertEqual(settingsURL.absoluteString, "zmeter://settings")
        XCTAssertEqual(providersSettingsURL.absoluteString, "zmeter://settings/providers")
        XCTAssertEqual(subsURL.absoluteString, "zmeter://subscriptions")
        XCTAssertEqual(subsYearURL.absoluteString, "zmeter://subscriptions?year=2026")

        XCTAssertEqual(WidgetDeepLink.parse(dashboardURL), .dashboard)
        XCTAssertEqual(WidgetDeepLink.parse(refreshURL), .refresh(silent: true))
        XCTAssertEqual(WidgetDeepLink.parse(silentRefreshURL), .refresh(silent: true))
        XCTAssertEqual(WidgetDeepLink.parse(settingsURL), .settings(tab: nil))
        XCTAssertEqual(WidgetDeepLink.parse(providersSettingsURL), .settings(tab: .providers))
        XCTAssertEqual(WidgetDeepLink.parse(subsURL), .subscriptions(year: nil))
        XCTAssertEqual(WidgetDeepLink.parse(subsYearURL), .subscriptions(year: 2026))

        let cases: [(String, WidgetDeepLink?)] = [
            ("zmeter://open", .dashboard),
            ("zmeter://", .dashboard),
            ("zmeter://reload", .refresh(silent: true)),
            ("zmeter://refresh?silent=0", .refresh(silent: false)),
            ("zmeter://refresh?background=false", .refresh(silent: false)),
            ("zmeter://refresh?background=true", .refresh(silent: true)),
            ("zmeter://REFRESH?SILENT=TRUE&extra=1", .refresh(silent: true)),
            ("zmeter://reload?silent=yes", .refresh(silent: true)),
            ("zmeter://refresh?silent", .refresh(silent: true)),
            ("zmeter://preferences?foo=bar", .settings(tab: nil)),
            ("zmeter://SETTINGS", .settings(tab: nil)),
            ("zmeter://settings/menubar", .settings(tab: .menuBar)),
            ("zmeter://settings/menu-bar", .settings(tab: .menuBar)),
            ("zmeter://settings?tab=providers", .settings(tab: .providers)),
            ("zmeter://settings?tab=general", .settings(tab: .general)),
            ("zmeter://ledger", .subscriptions(year: nil)),
            ("zmeter://subscriptions/2026", .subscriptions(year: 2026)),
            ("zmeter://LEDGER?YEAR=2025&foo=bar", .subscriptions(year: 2025)),
            ("zmeter://subscriptions?year=abc", .subscriptions(year: nil)),
            ("zmeter://subscriptions?year=1999", .subscriptions(year: nil)),
            ("zmeter://subscriptions?year=2101", .subscriptions(year: nil))
        ]
        for (raw, expected) in cases {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertEqual(WidgetDeepLink.parse(url), expected, "Route mismatch for \(raw)")
        }
    }

    @MainActor
    func testDebouncedWidgetReloaderCoalescesRapidCalls() {
        let expectation = expectation(description: "Single coalesced reload")
        var reloadCount = 0
        let reloader = DebouncedWidgetReloader(debounceInterval: 0.05) {
            reloadCount += 1
            expectation.fulfill()
        }

        reloader.scheduleReload()
        reloader.scheduleReload()
        reloader.scheduleReload()

        wait(for: [expectation], timeout: 1.0)
        XCTAssertEqual(reloadCount, 1)
    }

    @MainActor
    private func waitUntil(
        timeout: TimeInterval = 2.0,
        condition: () -> Bool
    ) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
    }

    @MainActor
    func testStoreSyncsWidgetSnapshotOnFlushAndSettingsChange() throws {
        let originalSettings = QuotaDisplayPersistence.load()
        addTeardownBlock {
            QuotaDisplayPersistence.save(originalSettings)
        }

        let dir = try makeTempDir()
        let fileURL = dir.appending(component: "widget-snapshot.json", directoryHint: .notDirectory)
        let snapshotStore = WidgetSnapshotStore(fileURL: fileURL)
        var reloadCount = 0
        let reloader = DebouncedWidgetReloader(debounceInterval: 0) {
            reloadCount += 1
        }
        let store = Store(widgetSnapshotStore: snapshotStore, widgetReloader: reloader)

        store.flushUpdates()
        waitUntil { reloadCount == 1 }
        let afterFlush = try XCTUnwrap(snapshotStore.load())
        XCTAssertEqual(afterFlush.schemaVersion, WidgetSnapshot.currentSchemaVersion)
        XCTAssertEqual(reloadCount, 1)

        let nextStyle: StatusBarProviderStyle = store.quotaSettings.providerStyles["z.ai"] == .bars
            ? .monochromeRings
            : .bars
        store.setStatusBarProviderStyle(nextStyle, forProvider: "z.ai")
        waitUntil { reloadCount == 2 }
        let afterStyle = try XCTUnwrap(snapshotStore.load())
        XCTAssertEqual(afterStyle.displaySettings.providerStyles["z.ai"], nextStyle)
        XCTAssertEqual(reloadCount, 2)
    }

    func testResolveAppGroupIdentifierSelectsSignedTeamGroupAndSkipsUnexpandedEntries() {
        XCTAssertEqual(
            WidgetSnapshotStore.resolveAppGroupIdentifier(entitledGroups: [
                "",
                "$(DEVELOPMENT_TEAM).com.zmeter.menubar",
                ".com.zmeter.menubar",
                "Y3P73NK9W9.com.zmeter.menubar"
            ]),
            "Y3P73NK9W9.com.zmeter.menubar"
        )
        XCTAssertEqual(
            WidgetSnapshotStore.resolveAppGroupIdentifier(entitledGroups: []),
            WidgetSnapshotStore.appGroupIdentifier
        )
    }
}

extension WidgetSnapshotTests {
    func testWidgetDeepLinkParseResultReportsStructuredErrors() throws {
        let errorCases: [(String, WidgetDeepLink.ParseError)] = [
            ("https://example.com/dashboard", .unsupportedScheme("https")),
            ("zmeter://unknown", .unknownRoute("unknown")),
            ("zmeter://settings/unknown", .invalidSettingsTab("unknown")),
            ("zmeter://settings?tab=unknown", .invalidSettingsTab("unknown")),
            ("zmeter://dashboard/extra", .unexpectedPath("extra")),
            ("zmeter://refresh/extra", .unexpectedPath("extra")),
            ("zmeter://settings/providers/extra", .unexpectedPath("providers/extra")),
            ("zmeter://subscriptions/abc", .unexpectedPath("abc"))
        ]
        for (raw, expectedError) in errorCases {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertEqual(WidgetDeepLink.parseResult(url), .failure(expectedError), "Error mismatch for \(raw)")
            XCTAssertNil(WidgetDeepLink.parse(url))
        }
    }
}

final class WidgetSnapshotRegressionTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "ZMeterWidgetRegTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    @MainActor
    private func waitUntil(timeout: TimeInterval = 2.0, condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
    }

    @MainActor
    func testSyncWidgetSnapshotOffloadsMainActorAndBoundsReloadsRegression() throws {
        let dir = try makeTempDir()
        let fileURL = dir.appending(component: "widget-snapshot.json", directoryHint: .notDirectory)
        let snapshotStore = WidgetSnapshotStore(fileURL: fileURL)
        let baseDate = Date(timeIntervalSince1970: 1_760_000_000)
        var reloadCount = 0
        let reloader = DebouncedWidgetReloader(
            debounceInterval: 0,
            minimumReloadInterval: 60,
            now: { baseDate },
            reloadHandler: { reloadCount += 1 }
        )
        defer { reloader.cancel() }

        let store = Store(widgetSnapshotStore: snapshotStore, widgetReloader: reloader)

        // Block background writeQueue to prove syncWidgetSnapshot performs zero synchronous I/O on @MainActor.
        let gate = DispatchSemaphore(value: 0)
        snapshotStore.writeQueue.async {
            gate.wait()
        }

        // 10 identical calls with advancing timestamps should diff down to a single queued write.
        for offset in 0 ..< 10 {
            store.syncWidgetSnapshot(now: baseDate.addingTimeInterval(Double(offset * 5)))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)))
        XCTAssertEqual(snapshotStore.writeAttemptCount, 0)

        // Mutate visible quota state 3 times rapidly while background queue is still blocked.
        for remaining in [80.0, 75.0, 70.0] {
            store.quotas = [
                ProviderQuota(
                    provider: "Z.ai",
                    canonicalKey: "z.ai",
                    plan: "GLM Coding Plan",
                    sessionRemainingPercent: remaining,
                    sessionResetsAt: baseDate.addingTimeInterval(3600),
                    sessionWindowDuration: QuotaWindowDuration.session,
                    weeklyRemainingPercent: 50.0,
                    weeklyResetsAt: baseDate.addingTimeInterval(86400),
                    weeklyWindowDuration: QuotaWindowDuration.weekly,
                    metrics: []
                )
            ]
            store.syncWidgetSnapshot(now: baseDate.addingTimeInterval(60))
        }

        gate.signal()
        snapshotStore.waitForPendingWrites()
        waitUntil { reloadCount == 1 }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))

        // Coalescing wrote only the latest payload once, and throttling bounded reloads to 1.
        XCTAssertEqual(snapshotStore.writeAttemptCount, 1)
        XCTAssertEqual(
            snapshotStore.load()?.statusBarQuotaMode.displayedQuotas.first?.sessionRemainingPercent,
            70.0
        )
        XCTAssertEqual(reloadCount, 1)
    }
}

final class WidgetDeepLinkDispatchTests: XCTestCase {
    private final class MockRunner: @unchecked Sendable {
        private let lock = NSLock()
        private var graphCount = 0

        func recordGraph() {
            lock.withLock { graphCount += 1 }
        }

        func currentGraphCount() -> Int {
            lock.withLock { graphCount }
        }
    }

    @MainActor
    private func makeDelegate(
        runner: MockRunner,
        activateApp: @escaping @MainActor () -> Void
    ) throws -> AppDelegate {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "ZMeterDeepLinkDispatch-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }

        let suiteName = "ZMeterTests.DeepLinkDispatch.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }

        let fixedNow = Date(timeIntervalSince1970: 1_760_000_000)
        let service = TokscaleService(
            userDefaults: defaults,
            now: { fixedNow },
            tokscaleCandidatePaths: ["/mock/tokscale"],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            shellWhichProvider: { _ in nil },
            isExecutableFile: { $0 == "/mock/tokscale" },
            commandRunner: { argv, _, _, _ in
                if argv.contains("graph") {
                    runner.recordGraph()
                    return Data(#"{"summary":{"totalTokens":0},"contributions":[]}"#.utf8)
                }
                return argv.contains("usage") ? Data("[]".utf8) : Data()
            }
        )
        let store = Store(
            service: service,
            defaults: defaults,
            now: { fixedNow },
            snapshotCache: SnapshotCache(cacheURL: dir.appending(component: "snapshot.json")),
            widgetSnapshotStore: WidgetSnapshotStore(fileURL: dir.appending(component: "widget.json")),
            widgetReloader: DebouncedWidgetReloader(debounceInterval: 0) {}
        )
        return AppDelegate(store: store, now: { fixedNow }, activateApp: activateApp)
    }

    @MainActor
    func testDeepLinkDispatchSilentRefreshSettingsDashboardAndSubscriptions() throws {
        _ = NSApplication.shared
        let runner = MockRunner()
        var activationCount = 0
        let delegate = try makeDelegate(runner: runner) { activationCount += 1 }
        delegate.setupStatusItem()
        delegate.setupPopover()
        delegate.popover.animates = false
        delegate.popover.behavior = .applicationDefined
        defer {
            delegate.popover.performClose(nil)
            if let item = delegate.statusItem {
                NSStatusBar.system.removeStatusItem(item)
                delegate.statusItem = nil
            }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        }

        // Silent refresh triggers refresh without activating app or opening popover.
        let silentURL = try XCTUnwrap(URL(string: "zmeter://refresh?silent=1"))
        XCTAssertTrue(delegate.handleDeepLink(silentURL))
        XCTAssertFalse(delegate.popover.isShown)
        XCTAssertEqual(activationCount, 0)
        let deadline = Date().addingTimeInterval(2.0)
        while runner.currentGraphCount() == 0, Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        XCTAssertEqual(runner.currentGraphCount(), 1)
        XCTAssertFalse(delegate.popover.isShown)

        // Settings route opens embedded settings inside the popover, activates app, and forwards parsed tab.
        let settingsMenuBarURL = try XCTUnwrap(URL(string: "zmeter://settings/menu-bar"))
        XCTAssertTrue(delegate.handleDeepLink(settingsMenuBarURL))
        XCTAssertTrue(delegate.store.isShowingSettings)
        XCTAssertEqual(delegate.store.selectedSettingsTab, .menuBar)
        let settingsProvidersURL = try XCTUnwrap(URL(string: "zmeter://settings?tab=providers"))
        XCTAssertTrue(delegate.handleDeepLink(settingsProvidersURL))
        XCTAssertTrue(delegate.store.isShowingSettings)
        XCTAssertEqual(delegate.store.selectedSettingsTab, .providers)
        XCTAssertEqual(activationCount, 2)

        // Dashboard route activates app, returns from settings to dashboard, and opens popover.
        let dashboardURL = try XCTUnwrap(URL(string: "zmeter://dashboard"))
        XCTAssertTrue(delegate.handleDeepLink(dashboardURL))
        XCTAssertFalse(delegate.store.isShowingSettings)
        XCTAssertEqual(activationCount, 3)

        // Subscriptions route activates app and forwards explicit or default year.
        var openedYears: [Int] = []
        delegate.store.onOpenSubscriptionLedger = { openedYears.append($0) }
        let subsYearURL = try XCTUnwrap(URL(string: "zmeter://subscriptions/2026"))
        let subsDefaultURL = try XCTUnwrap(URL(string: "zmeter://ledger"))
        XCTAssertTrue(delegate.handleDeepLink(subsYearURL))
        XCTAssertTrue(delegate.handleDeepLink(subsDefaultURL))
        XCTAssertEqual(activationCount, 5)
        XCTAssertEqual(openedYears.first, 2026)
        XCTAssertEqual(openedYears.count, 2)
    }

    @MainActor
    func testInvalidDeepLinkLogsRedactedWarningWithoutActivating() throws {
        let runner = MockRunner()
        var activationCount = 0
        let delegate = try makeDelegate(runner: runner) { activationCount += 1 }
        let logDir = FileManager.default.temporaryDirectory
            .appending(component: "ZMeterDeepLinkLog-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: logDir) }
        let logger = ZMeterLogger(logURL: logDir.appending(component: "zmeter.log", directoryHint: .notDirectory))
        delegate.logger = logger

        let invalidURL = try XCTUnwrap(
            URL(string: "zmeter://settings/unknown?token=sk-secret-token-1234567890&user=alice")
        )
        XCTAssertFalse(delegate.handleDeepLink(invalidURL))
        XCTAssertEqual(activationCount, 0)

        let lines = logger.recentLines(maxLines: 5)
        XCTAssertEqual(lines.count, 1)
        let logLine = try XCTUnwrap(lines.first)
        XCTAssertTrue(logLine.contains("\"level\":\"warning\""))
        XCTAssertTrue(logLine.contains("\"category\":\"deeplink\""))
        XCTAssertTrue(logLine.contains("\"stage\":\"invalid_settings_tab\""))
        XCTAssertFalse(logLine.contains("sk-secret-token-1234567890"))
        XCTAssertFalse(logLine.contains("alice"))
    }
}

extension WidgetSnapshotTests {
    func testAllQuotaItemsKeepsMultiAccountProfilesDistinctWithPerAccountStylesAndHideState() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let work = ProviderQuota(
            provider: "Claude", canonicalKey: "claude", accountKey: "claude:work", accountLabel: "Work",
            plan: "Max", sessionRemainingPercent: 82, sessionResetsAt: nil,
            weeklyRemainingPercent: 61, weeklyResetsAt: nil, metrics: []
        )
        let personal = ProviderQuota(
            provider: "Claude", canonicalKey: "claude", accountKey: "claude:personal", accountLabel: "Personal",
            plan: "Max", sessionRemainingPercent: 8, sessionResetsAt: nil,
            weeklyRemainingPercent: 19, weeklyResetsAt: nil, metrics: []
        )
        let settings = QuotaDisplaySettings(
            statusBarStyle: .rings,
            ringStyle: .rainbowSegments,
            providerStyles: ["claude:work": .rainbowRings, "claude:personal": .bars],
            statusBarProviderKeys: ["claude:work"],
            hasCustomized: true
        )
        let snapshot = WidgetSnapshot(
            generatedAt: now,
            tokenTotals: nil,
            quotas: [work, personal],
            displaySettings: settings
        )

        let items = snapshot.allQuotaItems
        XCTAssertEqual(items.map(\.id), ["claude:work", "claude:personal"])
        XCTAssertEqual(items.map(\.quota.displayTitle), ["Claude (Work)", "Claude (Personal)"])
        XCTAssertEqual(items.map(\.style), [.rainbowRings, .bars])

        var hiddenSettings = settings
        hiddenSettings.hideProvider("claude:personal")
        let hiddenSnapshot = WidgetSnapshot(
            generatedAt: now,
            tokenTotals: nil,
            quotas: [work, personal],
            displaySettings: hiddenSettings
        )
        XCTAssertEqual(hiddenSnapshot.allQuotaItems.map(\.id), ["claude:work"])
        XCTAssertEqual(hiddenSnapshot.allQuotaItems.first?.style, .rainbowRings)
    }
}
