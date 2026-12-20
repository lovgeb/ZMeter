import AppKit
import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore
import ZMeterShared

final class WidgetConfigurationTests: XCTestCase {
    private func makeQuota(
        provider: String,
        canonicalKey: String,
        plan: String = "Pro",
        session: Double = 75,
        weekly: Double = 55,
        sessionReset: Date? = nil,
        weeklyReset: Date? = nil
    ) -> ProviderQuota {
        ProviderQuota(
            provider: provider,
            canonicalKey: canonicalKey,
            plan: plan,
            sessionRemainingPercent: session,
            sessionResetsAt: sessionReset,
            sessionWindowDuration: QuotaWindowDuration.session,
            weeklyRemainingPercent: weekly,
            weeklyResetsAt: weeklyReset,
            weeklyWindowDuration: QuotaWindowDuration.weekly,
            metrics: [
                QuotaMetricItem(
                    label: "5h",
                    remainingPercent: session,
                    remainingLabel: nil,
                    resetsAt: sessionReset,
                    windowDuration: QuotaWindowDuration.session
                ),
                QuotaMetricItem(
                    label: "Weekly",
                    remainingPercent: weekly,
                    remainingLabel: nil,
                    resetsAt: weeklyReset,
                    windowDuration: QuotaWindowDuration.weekly
                )
            ]
        )
    }

    private func makeFourProviderSnapshot(now: Date) -> WidgetSnapshot {
        let quotas = [
            makeQuota(
                provider: "Z.ai", canonicalKey: "z.ai", plan: "GLM Coding Plan",
                session: 76, weekly: 54,
                sessionReset: now.addingTimeInterval(10 * 60), weeklyReset: now.addingTimeInterval(3 * 86400)
            ),
            makeQuota(
                provider: "Google One", canonicalKey: "google-one", plan: "AI Pro",
                session: 88, weekly: 68,
                sessionReset: now.addingTimeInterval(12 * 60), weeklyReset: now.addingTimeInterval(5 * 86400)
            ),
            makeQuota(
                provider: "Claude", canonicalKey: "claude", plan: "Max",
                session: 82, weekly: 61,
                sessionReset: now.addingTimeInterval(4 * 60), weeklyReset: now.addingTimeInterval(4 * 86400)
            ),
            makeQuota(
                provider: "Codex", canonicalKey: "codex", plan: "Pro",
                session: 45, weekly: 39,
                sessionReset: now.addingTimeInterval(2 * 60), weeklyReset: now.addingTimeInterval(6 * 86400)
            )
        ]
        let settings = QuotaDisplaySettings(
            statusBarStyle: .rings,
            ringStyle: .rainbowSegments,
            providerStyles: ["claude": .bars],
            statusBarProviderKeys: ["z.ai", "google-one", "claude"],
            hasCustomized: true
        )
        return WidgetSnapshot(
            generatedAt: now,
            tokenTotals: WidgetTokenTotals(todayTokens: 42_800_000, weekTokens: 312_400_000),
            quotas: quotas,
            displaySettings: settings
        )
    }

    func testResolvedQuotaItemsPinsSpecificProviderAndNormalizesAlias() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let snapshot = makeFourProviderSnapshot(now: now)

        let pinnedClaude = snapshot.resolvedQuotaItems(forProviderKey: "claude")
        XCTAssertEqual(pinnedClaude.map(\.id), ["claude"])
        XCTAssertEqual(pinnedClaude.first?.quota.provider, "Claude")
        XCTAssertEqual(pinnedClaude.first?.style, .bars)

        let pinnedZai = snapshot.primaryQuotaItem(forProviderKey: "Z.ai")
        XCTAssertEqual(pinnedZai?.id, "z.ai")
        XCTAssertEqual(pinnedZai?.quota.provider, "Z.ai")

        let pinnedCodex = snapshot.primaryQuotaItem(forProviderKey: "codex")
        XCTAssertEqual(pinnedCodex?.id, "codex")
        XCTAssertEqual(pinnedCodex?.quota.sessionRemainingPercent, 45)
    }

    func testResolvedQuotaItemsFallsBackCleanlyWhenPinnedProviderDisappears() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let snapshot = makeFourProviderSnapshot(now: now)

        // Missing pinned provider falls back to menu bar selection (capped at 3) or uncapped list.
        let fallbackCapped = snapshot.resolvedQuotaItems(forProviderKey: "nonexistent-provider", uncapped: false)
        XCTAssertEqual(fallbackCapped.map(\.id), ["z.ai", "google-one", "claude"])

        let fallbackUncapped = snapshot.resolvedQuotaItems(forProviderKey: "nonexistent-provider", uncapped: true)
        XCTAssertEqual(fallbackUncapped.map(\.id), ["z.ai", "google-one", "claude", "codex"])

        // Empty snapshot returns empty list for informative empty state.
        let emptySnapshot = WidgetSnapshot(
            generatedAt: now,
            tokenTotals: nil,
            quotas: [],
            displaySettings: .default
        )
        XCTAssertTrue(emptySnapshot.resolvedQuotaItems(forProviderKey: "claude").isEmpty)
        XCTAssertNil(emptySnapshot.primaryQuotaItem(forProviderKey: "claude"))
    }

    func testUncappedLargeWidgetItemsReturnAllFourProvidersWithoutTruncation() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let snapshot = makeFourProviderSnapshot(now: now)

        XCTAssertEqual(QuotaDisplaySettings.maxStatusBarProviders, 3)

        let mediumItems = snapshot.resolvedQuotaItems(forProviderKey: nil, uncapped: false)
        XCTAssertEqual(mediumItems.count, 3)
        XCTAssertEqual(mediumItems.map(\.id), ["z.ai", "google-one", "claude"])

        let largeItems = snapshot.resolvedQuotaItems(forProviderKey: nil, uncapped: true)
        XCTAssertEqual(largeItems.count, 4)
        XCTAssertEqual(largeItems.map(\.id), ["z.ai", "google-one", "claude", "codex"])
    }

    func testNextRefreshDateSchedulesPerPinnedProviderAndUncappedLargeWidget() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let snapshot = makeFourProviderSnapshot(now: now)

        // Pinned to Z.ai (resets in 10m) -> 10m + 5s, ignoring Claude (4m) and Codex (2m).
        let zaiNext = WidgetRefreshSchedule.nextRefreshDate(
            for: snapshot,
            providerKey: "z.ai",
            uncapped: false,
            now: now
        )
        XCTAssertEqual(zaiNext, now.addingTimeInterval(10 * 60 + 5))

        // Pinned to Claude (resets in 4m) -> 4m + 5s.
        let claudeNext = WidgetRefreshSchedule.nextRefreshDate(
            for: snapshot,
            providerKey: "claude",
            uncapped: false,
            now: now
        )
        XCTAssertEqual(claudeNext, now.addingTimeInterval(4 * 60 + 5))

        // Follow Menu Bar (capped to z.ai, google-one, claude) -> earliest is Claude (4m + 5s).
        let menuBarNext = WidgetRefreshSchedule.nextRefreshDate(
            for: snapshot,
            providerKey: nil,
            uncapped: false,
            now: now
        )
        XCTAssertEqual(menuBarNext, now.addingTimeInterval(4 * 60 + 5))

        // Uncapped large widget includes Codex (4th provider, resets in 2m) -> 2m + 5s.
        let largeNext = WidgetRefreshSchedule.nextRefreshDate(
            for: snapshot,
            providerKey: nil,
            uncapped: true,
            now: now
        )
        XCTAssertEqual(largeNext, now.addingTimeInterval(2 * 60 + 5))

        // Missing snapshot falls back to 15-minute default.
        XCTAssertEqual(
            WidgetRefreshSchedule.nextRefreshDate(for: nil, now: now),
            now.addingTimeInterval(15 * 60)
        )
    }

    @MainActor
    private func makeSilentRefreshDelegate(
        now: Date,
        onQuotaFetch: @escaping @Sendable () -> Void,
        onActivate: @escaping @MainActor () -> Void
    ) throws -> AppDelegate {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "ZMeterSilentRefreshTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }

        let suiteName = "ZMeterTests.SilentRefresh.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }

        let service = TokscaleService(
            userDefaults: defaults,
            now: { now },
            tokscaleCandidatePaths: ["/mock/tokscale"],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            shellWhichProvider: { _ in nil },
            isExecutableFile: { $0 == "/mock/tokscale" },
            commandRunner: { argv, _, _, _ in
                if argv.contains("graph") {
                    return Data(#"{"summary":{"totalTokens":0},"contributions":[]}"#.utf8)
                }
                if argv.contains("usage") {
                    onQuotaFetch()
                    return Data("[]".utf8)
                }
                return Data()
            }
        )
        let store = Store(
            service: service,
            now: { now },
            snapshotCache: SnapshotCache(
                cacheURL: dir.appending(component: "snapshot.json", directoryHint: .notDirectory)
            ),
            widgetSnapshotStore: WidgetSnapshotStore(
                fileURL: dir.appending(component: "widget-snapshot.json", directoryHint: .notDirectory)
            ),
            widgetReloader: DebouncedWidgetReloader(debounceInterval: 0) {}
        )
        return AppDelegate(store: store, now: { now }, activateApp: onActivate)
    }

    @MainActor
    func testSilentRefreshDeepLinkAndWidgetSignalDoNotActivateAppOrOpenPopover() throws {
        _ = NSApplication.shared
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let lock = NSLock()
        var quotaFetches = 0
        var activationCount = 0
        let delegate = try makeSilentRefreshDelegate(
            now: now,
            onQuotaFetch: { lock.withLock { quotaFetches += 1 } },
            onActivate: { activationCount += 1 }
        )
        delegate.setupStatusItem()
        delegate.setupPopover()
        delegate.popover.animates = false
        defer {
            delegate.popover.performClose(nil)
            if let item = delegate.statusItem {
                NSStatusBar.system.removeStatusItem(item)
                delegate.statusItem = nil
            }
        }

        let refreshURL = try XCTUnwrap(WidgetDeepLink.refreshURL)
        XCTAssertTrue(delegate.handleDeepLink(refreshURL))
        XCTAssertEqual(activationCount, 0)
        XCTAssertFalse(delegate.popover.isShown)

        delegate.handleWidgetRefreshSignal()
        XCTAssertEqual(activationCount, 0)
        XCTAssertFalse(delegate.popover.isShown)

        let deadline = Date().addingTimeInterval(2.0)
        while lock.withLock({ quotaFetches }) < 1, Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        XCTAssertGreaterThanOrEqual(lock.withLock { quotaFetches }, 1)
    }
}
