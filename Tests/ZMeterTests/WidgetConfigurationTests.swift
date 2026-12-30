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

    func testMissingPinnedProviderReturnsUnavailableStateInsteadOfSilentFallback() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let snapshot = makeFourProviderSnapshot(now: now)

        let resolution = snapshot.resolveProvider(forProviderKey: "nonexistent-provider", uncapped: false)
        XCTAssertEqual(
            resolution,
            .pinnedAbsent(canonicalKey: "nonexistent-provider", displayName: "Nonexistent Provider")
        )
        XCTAssertTrue(snapshot.resolvedQuotaItems(forProviderKey: "nonexistent-provider", uncapped: false).isEmpty)
        XCTAssertTrue(snapshot.resolvedQuotaItems(forProviderKey: "nonexistent-provider", uncapped: true).isEmpty)
        XCTAssertNil(snapshot.primaryQuotaItem(forProviderKey: "nonexistent-provider"))
        XCTAssertEqual(
            WidgetRefreshSchedule.nextRefreshDate(
                for: snapshot, providerKey: "nonexistent-provider", scope: .large, now: now
            ),
            now.addingTimeInterval(WidgetRefreshSchedule.defaultRefreshInterval)
        )

        let emptySnapshot = WidgetSnapshot(generatedAt: now, tokenTotals: nil, quotas: [], displaySettings: .default)
        XCTAssertEqual(
            emptySnapshot.resolveProvider(forProviderKey: "claude"),
            .pinnedAbsent(canonicalKey: "claude", displayName: "Claude")
        )
        XCTAssertEqual(emptySnapshot.resolveProvider(forProviderKey: nil), .followMenuBar([]))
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

    func testNextRefreshDateSchedulesPerPinnedProviderAndWidgetScope() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let snapshot = makeFourProviderSnapshot(now: now)

        // Pinned to Z.ai (resets in 10m) -> 10m + 5s, ignoring Claude (4m) and Codex (2m).
        let zaiNext = WidgetRefreshSchedule.nextRefreshDate(
            for: snapshot,
            providerKey: "z.ai",
            scope: .small,
            now: now
        )
        XCTAssertEqual(zaiNext, now.addingTimeInterval(10 * 60 + 5))

        // Pinned to Claude (resets in 4m) -> 4m + 5s.
        let claudeNext = WidgetRefreshSchedule.nextRefreshDate(
            for: snapshot,
            providerKey: "claude",
            scope: .medium,
            now: now
        )
        XCTAssertEqual(claudeNext, now.addingTimeInterval(4 * 60 + 5))

        // Small Follow Menu Bar only renders .first (Z.ai, 10m + 5s), ignoring 2nd/3rd providers.
        let smallNext = WidgetRefreshSchedule.nextRefreshDate(
            for: snapshot,
            providerKey: nil,
            scope: .small,
            now: now
        )
        XCTAssertEqual(smallNext, now.addingTimeInterval(10 * 60 + 5))

        // Medium Follow Menu Bar (capped to z.ai, google-one, claude) -> earliest is Claude (4m + 5s).
        let menuBarNext = WidgetRefreshSchedule.nextRefreshDate(
            for: snapshot,
            providerKey: nil,
            scope: .medium,
            now: now
        )
        XCTAssertEqual(menuBarNext, now.addingTimeInterval(4 * 60 + 5))

        // Large widget includes Codex (4th provider, resets in 2m) -> 2m + 5s.
        let largeNext = WidgetRefreshSchedule.nextRefreshDate(
            for: snapshot,
            providerKey: nil,
            scope: .large,
            now: now
        )
        XCTAssertEqual(largeNext, now.addingTimeInterval(2 * 60 + 5))

        // Missing snapshot falls back to 15-minute default.
        XCTAssertEqual(
            WidgetRefreshSchedule.nextRefreshDate(for: nil, now: now),
            now.addingTimeInterval(15 * 60)
        )
    }

    func testHiddenAndNonWindowProvidersAreExcludedFromPickerLargeAndPinnedResolution() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let balanceOnly = ProviderQuota(
            provider: "OpenRouter",
            canonicalKey: "openrouter",
            plan: "Credits",
            sessionRemainingPercent: nil,
            sessionResetsAt: nil,
            weeklyRemainingPercent: nil,
            weeklyResetsAt: nil,
            metrics: [
                QuotaMetricItem(label: "Balance", remainingPercent: nil, remainingLabel: "$12.50", resetsAt: nil)
            ]
        )
        let quotas = [
            makeQuota(provider: "Z.ai", canonicalKey: "z.ai"),
            makeQuota(provider: "Claude", canonicalKey: "claude"),
            balanceOnly
        ]
        let settings = QuotaDisplaySettings(
            statusBarProviderKeys: ["z.ai", "claude"],
            hiddenProviderKeys: ["claude"],
            hasCustomized: true
        )
        let snapshot = WidgetSnapshot(
            generatedAt: now,
            tokenTotals: nil,
            quotas: quotas,
            displaySettings: settings
        )

        XCTAssertEqual(snapshot.allQuotaItems.map(\.id), ["z.ai"])
        // Hidden pinned provider resolves to explicit hidden unavailable state instead of showing unrelated providers.
        XCTAssertEqual(
            snapshot.resolveProvider(forProviderKey: "claude"),
            .pinnedHidden(canonicalKey: "claude", displayName: "Claude")
        )
        XCTAssertTrue(snapshot.resolvedQuotaItems(forProviderKey: "claude").isEmpty)
        XCTAssertNil(snapshot.primaryQuotaItem(forProviderKey: "claude"))
        // Balance/credit-only provider resolves to explicit absent unavailable state with its snapshot name.
        XCTAssertEqual(
            snapshot.resolveProvider(forProviderKey: "openrouter", uncapped: true),
            .pinnedAbsent(canonicalKey: "openrouter", displayName: "OpenRouter")
        )
        XCTAssertTrue(snapshot.resolvedQuotaItems(forProviderKey: "openrouter", uncapped: true).isEmpty)
        XCTAssertEqual(snapshot.largeWidgetDisplaySlice(forProviderKey: nil).items.map(\.id), ["z.ai"])
    }

    func testLargeWidgetDisplaySliceCapsRowsAndComputesOverflowCount() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let quotas = (1 ... 8).map { index in
            makeQuota(
                provider: "Provider \(index)",
                canonicalKey: "provider-\(index)",
                sessionReset: now.addingTimeInterval(TimeInterval((10 - index) * 60))
            )
        }
        let snapshot = WidgetSnapshot(
            generatedAt: now,
            tokenTotals: nil,
            quotas: quotas,
            displaySettings: QuotaDisplaySettings(
                statusBarProviderKeys: ["provider-1", "provider-2", "provider-3"],
                hasCustomized: true
            )
        )

        let slice = snapshot.largeWidgetDisplaySlice(forProviderKey: nil)
        XCTAssertEqual(slice.items.count, WidgetSnapshot.maxLargeWidgetProviders)
        XCTAssertEqual(slice.overflowCount, 2)
        XCTAssertEqual(
            slice.items.map(\.id),
            ["provider-1", "provider-2", "provider-3", "provider-4", "provider-5", "provider-6"]
        )
        // Large timeline refresh follows visible 6 providers (provider-6 resets in 4m), not hidden overflow (2m).
        let largeNext = WidgetRefreshSchedule.nextRefreshDate(
            for: snapshot,
            providerKey: nil,
            scope: .large,
            now: now
        )
        XCTAssertEqual(largeNext, now.addingTimeInterval(4 * 60 + 5))
    }
}

private final class SilentRefreshFetchCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() {
        lock.withLock { count += 1 }
    }

    var value: Int {
        lock.withLock { count }
    }
}

@MainActor
extension WidgetConfigurationTests {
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
            defaults: defaults,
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

    func testSilentRefreshDeepLinkAndWidgetSignalDoNotActivateAppOrOpenPopover() throws {
        _ = NSApplication.shared
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let fetchCounter = SilentRefreshFetchCounter()
        var activationCount = 0
        let delegate = try makeSilentRefreshDelegate(
            now: now,
            onQuotaFetch: { fetchCounter.increment() },
            onActivate: { activationCount += 1 }
        )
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

        let refreshURL = try XCTUnwrap(WidgetDeepLink.silentRefreshURL)
        XCTAssertTrue(delegate.handleDeepLink(refreshURL))
        XCTAssertEqual(activationCount, 0)
        XCTAssertFalse(delegate.popover.isShown)

        delegate.handleWidgetRefreshSignal()
        XCTAssertEqual(activationCount, 0)
        XCTAssertFalse(delegate.popover.isShown)

        let deadline = Date().addingTimeInterval(2.0)
        while fetchCounter.value < 1, Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        XCTAssertGreaterThanOrEqual(fetchCounter.value, 1)
    }

    func testMultiAccountLargeSliceAndPinnedResolution() {
        let base = makeQuota(provider: "Claude", canonicalKey: "claude")
        let work = base.withAccount(accountKey: "claude:work", accountLabel: "Work")
        let alt = base.withAccount(accountKey: "claude:personal", accountLabel: "Personal")
        let snap = WidgetSnapshot(
            generatedAt: Date(timeIntervalSince1970: 0), tokenTotals: nil, quotas: [work, alt],
            displaySettings: QuotaDisplaySettings(providerStyles: ["claude:personal": .bars])
        )
        XCTAssertEqual(snap.allQuotaItems.map(\.id), ["claude:personal", "claude:work"])
        XCTAssertEqual(snap.primaryQuotaItem(forProviderKey: "claude:personal")?.style, .bars)
        XCTAssertEqual(snap.primaryQuotaItem(forProviderKey: "claude")?.id, "claude:personal")
    }
}
