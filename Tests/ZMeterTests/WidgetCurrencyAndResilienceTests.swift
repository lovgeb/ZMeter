import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore
@testable import ZMeterShared

final class WidgetCurrencyAndResilienceTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "ZMeterWidgetResilience-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func makeQuota(
        provider: String,
        canonicalKey: String,
        accountKey: String? = nil,
        accountLabel: String? = nil,
        session: Double = 75,
        weekly: Double = 55,
        now: Date
    ) -> ProviderQuota {
        let sessionReset = now.addingTimeInterval(3600)
        let weeklyReset = now.addingTimeInterval(86400 * 3)
        return ProviderQuota(
            provider: provider,
            canonicalKey: canonicalKey,
            accountKey: accountKey,
            accountLabel: accountLabel,
            plan: "Pro",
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
                    label: "7d",
                    remainingPercent: weekly,
                    remainingLabel: nil,
                    resetsAt: weeklyReset,
                    windowDuration: QuotaWindowDuration.weekly
                )
            ]
        )
    }

    func testLegacySnapshotDecodesWithUSDFallbackAndCurrencyContextRoundTrips() throws {
        let legacyJSON = """
        {
          "schemaVersion": 1,
          "generatedAt": "2026-06-15T12:00:00Z",
          "quotas": [],
          "displaySettings": {},
          "isQuotaStale": false,
          "subscribedProviderKeys": [],
          "providerTokenUsage": {}
        }
        """
        let decodedLegacy = try WidgetSnapshotStore.makeDecoder().decode(
            WidgetSnapshot.self,
            from: Data(legacyJSON.utf8)
        )
        XCTAssertNil(decodedLegacy.currencyContext)
        XCTAssertEqual(decodedLegacy.resolvedCurrencyDisplayContext.currency, .usd)

        let eurContext = WidgetCurrencyContext(currency: .eur, usdToCurrencyRate: 0.92)
        let jpyContext = WidgetCurrencyContext(currency: .jpy, usdToCurrencyRate: 155.0)
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let snapshot = WidgetSnapshot(
            generatedAt: now,
            tokenTotals: nil,
            quotas: [],
            displaySettings: .default,
            spendBudget: WidgetSnapshot.makePlaceholderSpendBudget(),
            currencyContext: eurContext
        )

        let encoded = try WidgetSnapshotStore.makeEncoder().encode(snapshot)
        let decoded = try WidgetSnapshotStore.makeDecoder().decode(WidgetSnapshot.self, from: encoded)
        XCTAssertEqual(decoded.currencyContext, eurContext)
        XCTAssertEqual(decoded.resolvedCurrencyDisplayContext.currency, .eur)
        XCTAssertEqual(
            Fmt.currency(14.80, currency: .eur, exchangeRates: decoded.resolvedCurrencyDisplayContext.exchangeRates),
            "€13.62"
        )
        XCTAssertEqual(
            SpendBudgetFormatter.cap(25.00, currencyContext: decoded.resolvedCurrencyDisplayContext),
            "€23"
        )
        XCTAssertEqual(
            Fmt.currency(10.0, currency: .jpy, exchangeRates: jpyContext.displayContext.exchangeRates),
            "¥1550"
        )
    }

    func testRenderFingerprintInvalidatesOnCurrencyAndFXRateChanges() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let usdSnapshot = WidgetSnapshot(
            generatedAt: now,
            tokenTotals: nil,
            quotas: [],
            displaySettings: .default,
            currencyContext: .usdFallback
        )
        let eurAt92 = WidgetSnapshot(
            generatedAt: now,
            tokenTotals: nil,
            quotas: [],
            displaySettings: .default,
            currencyContext: WidgetCurrencyContext(currency: .eur, usdToCurrencyRate: 0.92)
        )
        let eurAt95 = WidgetSnapshot(
            generatedAt: now,
            tokenTotals: nil,
            quotas: [],
            displaySettings: .default,
            currencyContext: WidgetCurrencyContext(currency: .eur, usdToCurrencyRate: 0.95)
        )

        XCTAssertNotEqual(usdSnapshot.renderFingerprint, eurAt92.renderFingerprint)
        XCTAssertNotEqual(eurAt92.renderFingerprint, eurAt95.renderFingerprint)
    }

    func testQuotaHistoryRecordsSeparateSeriesForMultiAccountSameProvider() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let primary = makeQuota(
            provider: "Z.ai",
            canonicalKey: "z.ai",
            accountKey: "z.ai",
            session: 82,
            weekly: 64,
            now: now
        )
        let work = makeQuota(
            provider: "Z.ai",
            canonicalKey: "z.ai",
            accountKey: "z.ai:work",
            accountLabel: "Work",
            session: 35,
            weekly: 20,
            now: now
        )

        var history = QuotaHistorySnapshot()
        let outcome = history.recordDetailed(quotas: [primary, work], at: now)
        XCTAssertTrue(outcome.hasStructuralChange)
        XCTAssertEqual(history.series(for: "z.ai", window: .session)?.activeSamples.first?.remainingPercent, 82)
        XCTAssertEqual(history.series(for: "z.ai:work", window: .session)?.activeSamples.first?.remainingPercent, 35)
        XCTAssertEqual(history.series(for: "z.ai", window: .weekly)?.activeSamples.first?.remainingPercent, 64)
        XCTAssertEqual(history.series(for: "z.ai:work", window: .weekly)?.activeSamples.first?.remainingPercent, 20)
    }

    private func makeBurndownSeries(
        key: String,
        remaining: Double,
        now: Date
    ) -> WidgetQuotaBurndownSeries {
        let resetsAt = now.addingTimeInterval(3600)
        let sample = QuotaHistorySample(
            capturedAt: now,
            remainingPercent: remaining,
            resetsAt: resetsAt,
            windowDuration: QuotaWindowDuration.session
        )
        return WidgetQuotaBurndownSeries(
            providerKey: key,
            window: .session,
            resetsAt: resetsAt,
            windowDuration: QuotaWindowDuration.session,
            samples: [sample]
        )
    }

    func testBurndownLookupSupportsMultiAccountSameProvider() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let primaryQuota = makeQuota(provider: "Z.ai", canonicalKey: "z.ai", accountKey: "z.ai", now: now)
        let workQuota = makeQuota(provider: "Z.ai", canonicalKey: "z.ai", accountKey: "z.ai:work", now: now)

        let multiSnapshot = WidgetSnapshot(
            generatedAt: now,
            tokenTotals: nil,
            quotas: [primaryQuota, workQuota],
            displaySettings: .default,
            quotaBurndown: [
                makeBurndownSeries(key: "z.ai", remaining: 80, now: now),
                makeBurndownSeries(key: "z.ai:work", remaining: 30, now: now)
            ]
        )
        let primarySeries = multiSnapshot.burndownSeries(forProviderKey: "z.ai", window: .session)
        let workSeries = multiSnapshot.burndownSeries(forProviderKey: "z.ai:work", window: .session)
        XCTAssertEqual(primarySeries?.samples.first?.remainingPercent, 80)
        XCTAssertEqual(workSeries?.samples.first?.remainingPercent, 30)
    }

    func testBurndownLookupLegacyCanonicalFallbackWithoutCrossAccountBleed() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let primaryQuota = makeQuota(provider: "Z.ai", canonicalKey: "z.ai", accountKey: "z.ai", now: now)
        let workQuota = makeQuota(provider: "Z.ai", canonicalKey: "z.ai", accountKey: "z.ai:work", now: now)
        let canonicalSeries = makeBurndownSeries(key: "z.ai", remaining: 80, now: now)

        let noBleedSnapshot = WidgetSnapshot(
            generatedAt: now,
            tokenTotals: nil,
            quotas: [primaryQuota, workQuota],
            displaySettings: .default,
            quotaBurndown: [canonicalSeries]
        )
        XCTAssertNil(noBleedSnapshot.burndownSeries(forProviderKey: "z.ai:work", window: .session))

        let legacySingleSnapshot = WidgetSnapshot(
            generatedAt: now,
            tokenTotals: nil,
            quotas: [workQuota],
            displaySettings: .default,
            quotaBurndown: [canonicalSeries]
        )
        let fallbackSeries = legacySingleSnapshot.burndownSeries(forProviderKey: "z.ai:work", window: .session)
        XCTAssertEqual(fallbackSeries?.samples.first?.remainingPercent, 80)
    }
}

final class WidgetSwitcherSlotAndStoreSyncTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "ZMeterWidgetSwitcherSlots-\(UUID().uuidString)", directoryHint: .isDirectory)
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

    func testSwitcherSlotsPersistIndependentlySurviveReorderAndMigrateLegacyIndex() throws {
        let dir = try makeTempDir()
        let fileURL = dir.appending(component: "widget-switcher-state.json", directoryHint: .notDirectory)
        let store = WidgetProviderSwitcherStore(fileURL: fileURL)
        let now = Date(timeIntervalSince1970: 1_760_000_000)

        let legacyJSON = """
        {"selectedIndex": 2, "updatedAt": "2026-06-15T12:00:00Z"}
        """
        try Data(legacyJSON.utf8).write(to: fileURL)

        let baseSnapshot = WidgetSnapshot.placeholder(now: now)
        let migratedSlot1 = try XCTUnwrap(store.resolveSelection(from: baseSnapshot, slot: .slot1))
        XCTAssertEqual(migratedSlot1.item.quota.accountKey, "claude")
        XCTAssertEqual(migratedSlot1.index, 2)

        let stepSlot1 = try XCTUnwrap(store.step(delta: 1, snapshot: baseSnapshot, slot: .slot1, now: now))
        XCTAssertEqual(stepSlot1.item.quota.accountKey, "codex")

        let stepSlot2 = try XCTUnwrap(store.step(delta: 1, snapshot: baseSnapshot, slot: .slot2, now: now))
        XCTAssertEqual(stepSlot2.item.quota.accountKey, "google-one")

        // Reorder providers and insert an extra account; both slots stay locked to their selected accounts.
        let reordered = WidgetSnapshot(
            generatedAt: now,
            tokenTotals: baseSnapshot.tokenTotals,
            quotas: Array(baseSnapshot.quotas.reversed()),
            displaySettings: QuotaDisplaySettings(
                statusBarProviderKeys: ["codex", "claude", "google-one", "z.ai"],
                hasCustomized: true
            )
        )
        XCTAssertEqual(store.resolveSelection(from: reordered, slot: .slot1)?.item.quota.accountKey, "codex")
        XCTAssertEqual(store.resolveSelection(from: reordered, slot: .slot2)?.item.quota.accountKey, "google-one")

        // Remove codex; slot1 clamps to index 0 while slot2 remains on google-one.
        let withoutCodex = WidgetSnapshot(
            generatedAt: now,
            tokenTotals: baseSnapshot.tokenTotals,
            quotas: baseSnapshot.quotas.filter { $0.accountKey != "codex" },
            displaySettings: baseSnapshot.displaySettings
        )
        XCTAssertEqual(store.resolveSelection(from: withoutCodex, slot: .slot1)?.index, 0)
        XCTAssertEqual(store.resolveSelection(from: withoutCodex, slot: .slot2)?.item.quota.accountKey, "google-one")

        let persistedData = try Data(contentsOf: fileURL)
        XCTAssertLessThan(persistedData.count, WidgetProviderSwitcherStore.maxStateBytes)
    }

    @MainActor
    func testStoreSyncsWidgetSnapshotOnPreferredCurrencyAndFXRateRefresh() throws {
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

        store.setPreferredCurrency(.fixed(.eur))
        waitUntil { reloadCount == 1 }
        let afterEUR = try XCTUnwrap(snapshotStore.load())
        XCTAssertEqual(afterEUR.currencyContext?.currency, .eur)

        let updatedTable = ExchangeRateTable(
            base: .usd,
            rates: [.eur: 0.97],
            updatedAt: Date(timeIntervalSince1970: 1_760_000_000),
            source: .live
        )
        store.applyRefreshedExchangeRates(updatedTable)
        waitUntil { reloadCount == 2 }
        let afterFX = try XCTUnwrap(snapshotStore.load())
        XCTAssertEqual(afterFX.currencyContext?.currency, .eur)
        XCTAssertEqual(afterFX.currencyContext?.usdToCurrencyRate ?? 0, 0.97, accuracy: 1e-6)
    }
}
