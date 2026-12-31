import AppKit
import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore
@testable import ZMeterShared

@MainActor
final class QuotaContextCountdownTooltipTests: XCTestCase {
    private let anchorDate = Date(timeIntervalSince1970: 1_760_000_000)

    func testApplyQuotaSettingsReusesSingleContextModeResolveAndCachedSnapshot() throws {
        let currentNow = anchorDate
        let store = try makeStore { currentNow }
        let claude = makeQuota(
            provider: "Claude",
            canonicalKey: "claude",
            sessionRemaining: 76,
            sessionResetsAt: currentNow.addingTimeInterval(3 * 3600)
        )
        let codex = makeQuota(
            provider: "Codex",
            canonicalKey: "codex",
            sessionRemaining: 64,
            sessionResetsAt: currentNow.addingTimeInterval(4 * 3600)
        )
        store.snapshot = makeSnapshot(at: currentNow)
        store.quotas = [claude, codex]

        let delegate = AppDelegate(store: store, now: { currentNow })
        store.onUpdate = { [weak delegate] in delegate?.updateTitle() }
        delegate.setupStatusItem()
        defer { delegate.removeAllStatusItems() }
        delegate.updateTitle()

        let contextBuildsBefore = store.quotaDefaultContextBuildCount
        let modeResolvesBefore = store.statusBarModeResolveCount
        let cachedBuildsBefore = store.cachedSnapshotBuildCount
        let localAPISyncsBefore = store.localAPISyncCount

        var next = store.quotaSettings
        next.statusBarProviderKeys = ["claude", "codex"]
        next.hasCustomized = true
        next.dailySpendCapUSD = 25
        store.applyQuotaSettings(next)

        XCTAssertEqual(store.quotaDefaultContextBuildCount - contextBuildsBefore, 1)
        XCTAssertEqual(store.statusBarModeResolveCount - modeResolvesBefore, 1)
        XCTAssertEqual(store.cachedSnapshotBuildCount - cachedBuildsBefore, 1)
        XCTAssertEqual(store.localAPISyncCount - localAPISyncsBefore, 1)
        XCTAssertEqual(
            store.localAPIStateBox.snapshot.cachedSnapshot.statusBarProviderKeys,
            ["claude", "codex"]
        )
    }

    func testCountdownTickWithUnchangedLimitingSelectionSkipsLocalAPISync() throws {
        var currentNow = anchorDate
        let resetDate = anchorDate.addingTimeInterval(3600 + 40)
        let store = try makeStore { currentNow }
        let claude = makeQuota(
            provider: "Claude",
            canonicalKey: "claude",
            sessionRemaining: 80,
            sessionResetsAt: resetDate
        )
        store.quotas = [claude]

        var settings = QuotaDisplaySettings.default
        settings.statusBarProviderKeys = ["claude"]
        settings.hasCustomized = true
        settings.setReadoutMode(.resetCountdown)
        store.applyQuotaSettings(settings)

        let localAPISyncsBefore = store.localAPISyncCount
        let snapshotBuildsBefore = store.localAPISnapshotBuildCount
        let localAPISnapshotBefore = store.localAPIStateBox.snapshot

        currentNow = anchorDate.addingTimeInterval(40)
        store.handleReadoutCountdownTick()

        XCTAssertEqual(store.statusBarState.content.readoutText, "1h")
        XCTAssertEqual(store.localAPISyncCount, localAPISyncsBefore)
        XCTAssertEqual(store.localAPISnapshotBuildCount, snapshotBuildsBefore)
        XCTAssertEqual(store.localAPIStateBox.snapshot, localAPISnapshotBefore)

        // Direct statusBarNow and updateReadoutCountdownTimer also skip local API sync.
        currentNow = anchorDate.addingTimeInterval(100)
        store.statusBarNow = currentNow
        store.updateReadoutCountdownTimer()

        XCTAssertEqual(store.localAPISyncCount, localAPISyncsBefore)
        XCTAssertEqual(store.localAPISnapshotBuildCount, snapshotBuildsBefore)
    }

    func testAutoLimitingCountdownTickSyncsLocalAPIWhenLimitingSelectionChanges() throws {
        var currentNow = anchorDate
        let store = try makeStore { currentNow }
        // At anchorDate: claude has 1h elapsed of 5h with 50% used (predictedShortfall) and beats codex.
        // At anchorDate + 3h30m: claude drops to comfortable (remainingPercent 50%), so codex (20%) wins.
        let claude = makeQuota(
            provider: "Claude",
            canonicalKey: "claude",
            sessionRemaining: 50,
            sessionResetsAt: anchorDate.addingTimeInterval(4 * 3600),
            sessionWindowDuration: QuotaWindowDuration.session,
            weeklyRemaining: 90,
            weeklyResetsAt: nil
        )
        let codex = makeQuota(
            provider: "Codex",
            canonicalKey: "codex",
            sessionRemaining: 20,
            sessionResetsAt: nil,
            sessionWindowDuration: nil,
            weeklyRemaining: 90,
            weeklyResetsAt: nil
        )
        store.quotas = [claude, codex]

        var settings = QuotaDisplaySettings.default
        settings.setStatusBarSourceMode(.autoLimiting)
        settings.setReadoutMode(.percentAndReset)
        store.applyQuotaSettings(settings)

        XCTAssertEqual(store.limitingQuotaSelection?.providerKey, "claude")

        let localAPISyncsBefore = store.localAPISyncCount
        let snapshotBuildsBefore = store.localAPISnapshotBuildCount

        currentNow = anchorDate.addingTimeInterval(3 * 3600 + 30 * 60)
        store.handleReadoutCountdownTick()

        XCTAssertEqual(store.limitingQuotaSelection?.providerKey, "codex")
        XCTAssertEqual(store.localAPISyncCount - localAPISyncsBefore, 1)
        XCTAssertEqual(store.localAPISnapshotBuildCount - snapshotBuildsBefore, 1)
        XCTAssertEqual(store.localAPIStateBox.snapshot.cachedSnapshot.statusBarProviderKeys, ["codex"])
    }

    func testUnrelatedStoreUpdateSkipsTooltipRebuildAndDegradedMinuteBucketRebuilds() throws {
        var currentNow = anchorDate
        let store = try makeStore { currentNow }
        let claude = makeQuota(
            provider: "Claude",
            canonicalKey: "claude",
            sessionRemaining: 75,
            sessionResetsAt: anchorDate.addingTimeInterval(2 * 3600)
        )
        store.snapshot = makeSnapshot(at: currentNow)
        store.quotas = [claude]
        store.lastSuccessfulQuotaFetch = anchorDate.addingTimeInterval(-120)

        let delegate = AppDelegate(store: store, now: { currentNow })
        store.onUpdate = { [weak delegate] in delegate?.updateTitle() }
        delegate.setupStatusItem()
        defer { delegate.removeAllStatusItems() }

        delegate.updateTitle()
        let tooltipBuildsAfterInitial = delegate.statusTooltipBuildCount
        let headerBuildsAfterInitial = delegate.tooltipUsageHeaderBuildCount
        XCTAssertEqual(tooltipBuildsAfterInitial, 1)
        XCTAssertEqual(headerBuildsAfterInitial, 1)

        // Unrelated Store mutation invoking onUpdate?() produces 0 tooltip rebuilds.
        store.loading = true
        store.onUpdate?()
        XCTAssertEqual(delegate.statusTooltipBuildCount, tooltipBuildsAfterInitial)
        XCTAssertEqual(delegate.tooltipUsageHeaderBuildCount, headerBuildsAfterInitial)

        // Degraded quotaHealth triggers a rebuild, skips within same minute bucket, and rebuilds on next minute.
        store.quotaHealth = makeDegradedHealth(at: currentNow)
        store.onUpdate?()
        XCTAssertEqual(delegate.statusTooltipBuildCount, tooltipBuildsAfterInitial + 1)

        currentNow = anchorDate.addingTimeInterval(20)
        store.onUpdate?()
        XCTAssertEqual(delegate.statusTooltipBuildCount, tooltipBuildsAfterInitial + 1)

        currentNow = anchorDate.addingTimeInterval(65)
        store.onUpdate?()
        XCTAssertEqual(delegate.statusTooltipBuildCount, tooltipBuildsAfterInitial + 2)
    }

    func testSeparateProviderStatusItemsFilterAgentsOnceAndMatchBaselineTooltips() throws {
        let currentNow = anchorDate
        let store = try makeStore { currentNow }
        let quotas = [
            makeQuota(
                provider: "Claude",
                canonicalKey: "claude",
                sessionRemaining: 82,
                sessionResetsAt: currentNow.addingTimeInterval(3 * 3600)
            ),
            makeQuota(
                provider: "Codex",
                canonicalKey: "codex",
                sessionRemaining: 54,
                sessionResetsAt: currentNow.addingTimeInterval(2 * 3600)
            ),
            makeQuota(
                provider: "Z.ai",
                canonicalKey: "z.ai",
                sessionRemaining: 68,
                sessionResetsAt: currentNow.addingTimeInterval(4 * 3600)
            )
        ]
        store.snapshot = makeSnapshot(at: currentNow)
        store.quotas = quotas

        var settings = QuotaDisplaySettings.default
        settings.statusBarProviderKeys = ["claude", "codex", "z.ai"]
        settings.hasCustomized = true
        settings.statusBarLayoutMode = .separateItems
        store.applyQuotaSettings(settings)

        let delegate = AppDelegate(store: store, now: { currentNow })
        store.onUpdate = { [weak delegate] in delegate?.updateTitle() }
        delegate.setupStatusItem()
        defer { delegate.removeAllStatusItems() }

        let tooltipBuildsBefore = delegate.statusTooltipBuildCount
        let headerBuildsBefore = delegate.tooltipUsageHeaderBuildCount
        delegate.updateTitle()

        XCTAssertEqual(delegate.providerStatusItemOrder, ["claude", "codex", "z.ai"])
        XCTAssertEqual(delegate.statusTooltipBuildCount - tooltipBuildsBefore, 3)
        XCTAssertEqual(delegate.tooltipUsageHeaderBuildCount - headerBuildsBefore, 1)

        for quota in quotas {
            let buttonTooltip = delegate.providerStatusItems[quota.accountKey]?.statusItem.button?.toolTip
            XCTAssertEqual(buttonTooltip, expectedProviderTooltip(for: quota, store: store, now: currentNow))
        }

        let tooltipBuildsAfter = delegate.statusTooltipBuildCount
        let headerBuildsAfter = delegate.tooltipUsageHeaderBuildCount
        store.onUpdate?()
        XCTAssertEqual(delegate.statusTooltipBuildCount, tooltipBuildsAfter)
        XCTAssertEqual(delegate.tooltipUsageHeaderBuildCount, headerBuildsAfter)
    }
}

private extension QuotaContextCountdownTooltipTests {
    func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "ZMeterQuotaOptimizationTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    func makeStore(now: @escaping () -> Date) throws -> Store {
        let dir = try makeTempDir()
        let suiteName = "com.zmeter.tests.quotaopt.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }

        let store = Store(
            defaults: defaults,
            now: now,
            snapshotCache: SnapshotCache(cacheURL: dir.appending(component: "snap.json", directoryHint: .notDirectory)),
            quotaHistoryStore: QuotaHistoryStore(
                historyURL: dir.appending(component: "quota-history.json", directoryHint: .notDirectory)
            )
        )
        store.localAPIServer = LoopbackHTTPServer(stateBox: store.localAPIStateBox) { _ in }
        return store
    }

    func makeQuota(
        provider: String,
        canonicalKey: String,
        sessionRemaining: Double,
        sessionResetsAt: Date?,
        sessionWindowDuration: TimeInterval? = QuotaWindowDuration.session,
        weeklyRemaining: Double = 70.0,
        weeklyResetsAt: Date? = nil
    ) -> ProviderQuota {
        let metrics = [
            QuotaMetricItem(
                label: "5h",
                remainingPercent: sessionRemaining,
                remainingLabel: nil,
                resetsAt: sessionResetsAt,
                windowDuration: sessionWindowDuration
            ),
            QuotaMetricItem(
                label: "Weekly",
                remainingPercent: weeklyRemaining,
                remainingLabel: nil,
                resetsAt: weeklyResetsAt,
                windowDuration: weeklyResetsAt != nil ? QuotaWindowDuration.weekly : nil
            )
        ]
        return ProviderQuota(
            provider: provider,
            canonicalKey: canonicalKey,
            plan: "Pro",
            sessionRemainingPercent: sessionRemaining,
            sessionResetsAt: sessionResetsAt,
            sessionWindowDuration: sessionWindowDuration,
            weeklyRemainingPercent: weeklyRemaining,
            weeklyResetsAt: weeklyResetsAt,
            weeklyWindowDuration: weeklyResetsAt != nil ? QuotaWindowDuration.weekly : nil,
            metrics: metrics
        )
    }

    func makeSnapshot(at date: Date) -> UsageSnapshot {
        let graph = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: 120_000),
            contributions: []
        )
        return SnapshotBuilder.build(from: graph, now: date)
    }

    func makeDegradedHealth(at date: Date) -> QuotaHealthState {
        QuotaHealthState(
            sources: [
                SourceHealth.failed(
                    source: .tokscale,
                    error: TokscaleError.executionFailed(exitCode: 500, message: "timeout"),
                    at: date
                )
            ],
            isStale: true,
            isDismissed: false
        )
    }

    func expectedProviderTooltip(for quota: ProviderQuota, store: Store, now: Date) -> String {
        AppDelegate.statusTooltip(
            snapshot: store.snapshot,
            installedInventory: store.installedAgentInventory,
            statusBarQuotas: [quota],
            activeQuotas: [quota],
            statusBarStyle: store.quotaSettings.statusBarStyle,
            ringStyle: store.quotaSettings.ringStyle,
            providerStyles: store.quotaSettings.providerStyles,
            quotaOrientation: store.quotaSettings.quotaOrientation,
            resetTimeDisplayStyle: store.quotaSettings.resetTimeDisplayStyle,
            paceSchedule: store.quotaSettings.paceSchedule,
            lastError: store.lastError,
            errorMessage: store.errorMessage,
            quotaHealth: store.quotaHealth,
            lastSuccessfulQuotaFetch: store.lastSuccessfulQuotaFetch,
            providerStatuses: [:],
            limitingSelection: nil,
            now: now
        )
    }
}
