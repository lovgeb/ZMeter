import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class LocalPricingIntegrationTests: XCTestCase {
    private func makeUTCContext() throws -> (calendar: Calendar, now: Date) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 12)))
        return (calendar, now)
    }

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-pricing-int-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    func testAllFourLocalReadersResolveFromOverlayZeroRulesAndBundledFallback() throws {
        let ctx = try makeUTCContext()
        let dir = try makeTempDirectory()
        let fileURL = dir.appending(component: LocalPricingResolver.fileName, directoryHint: .notDirectory)
        let payload = #"{"autoclaw/custom-relay-model": {"input": 2.0, "output": 8.0, "cacheRead": 0.2}}"#
        try Data(payload.utf8).write(to: fileURL)
        let resolver = LocalPricingResolver.load(from: fileURL, allowedDirectory: dir)

        let usage = DayModelUsage(
            messages: 4, input: 1_000_000, output: 1_000_000, cacheRead: 0, cacheWrite: 0, reasoning: 0
        )
        var autoclaw = AutoClawSummary()
        autoclaw.daily["2026-12-15"] = ["custom-relay-model": usage]
        var deveco = DevecoSummary()
        deveco.daily["2026-12-15"] = ["glm-4.7": usage]
        var t3Summary = T3Summary()
        t3Summary.daily["2026-12-15"] = ["qwen3-coder": usage]
        var antigravity = AntigravitySummary()
        antigravity.daily["2026-12-15"] = ["gemini-2.5-pro": usage]

        let emptyGraph = GraphJSON(summary: GraphJSON.Summary(totalTokens: 0), contributions: [])
        let snapshot = SnapshotBuilder.build(
            from: emptyGraph,
            autoclaw: autoclaw,
            deveco: deveco,
            t3: t3Summary,
            antigravity: antigravity,
            now: ctx.now,
            calendar: ctx.calendar,
            pricingResolver: resolver
        )

        let month = snapshot.period(.month)
        XCTAssertEqual(month.estimatedCostUSD(forAgent: SnapshotBuilder.autoclawID), 10.0, accuracy: 0.0001)
        XCTAssertEqual(month.estimatedCostUSD(forAgent: SnapshotBuilder.devecoID), 2.80, accuracy: 0.0001)
        XCTAssertEqual(month.estimatedCostUSD(forAgent: SnapshotBuilder.t3ID), 0.0, accuracy: 0.0001)
        XCTAssertEqual(month.estimatedCostUSD(forAgent: SnapshotBuilder.antigravityID), 11.25, accuracy: 0.0001)
        XCTAssertEqual(month.estimatedCostUSD, 24.05, accuracy: 0.0001)
        XCTAssertEqual(month.unpricedAgentCount, 0)
        XCTAssertFalse(month.hasPartialCostCoverage)

        let rebuilt = SnapshotBuilder.buildPeriodSnapshot(
            period: .month, offset: 0, days: snapshot.dailyContributions, now: ctx.now, calendar: ctx.calendar
        )
        XCTAssertEqual(rebuilt.estimatedCostUSD, 24.05, accuracy: 0.0001)
        XCTAssertEqual(rebuilt.unpricedAgentCount, 0)
    }

    @MainActor
    func testZeroCostPricedPeriodUIFormatting() throws {
        let ctx = try makeUTCContext()
        let ollamaRow = GraphJSON.ClientRow(
            client: "opencode",
            modelId: "qwen3-coder",
            providerId: "ollama",
            tokens: GraphJSON.TokenBreakdown(
                input: 100_000, output: 50000, cacheRead: 200_000, cacheWrite: 0, reasoning: 0
            ),
            cost: nil
        )
        let graph = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: ollamaRow.tokens.total),
            contributions: [
                GraphJSON.Contribution(
                    date: "2026-12-15",
                    totals: GraphJSON.Totals(tokens: ollamaRow.tokens.total, messages: 5),
                    clients: [ollamaRow]
                )
            ]
        )
        let snapshot = SnapshotBuilder.build(
            from: graph,
            now: ctx.now,
            calendar: ctx.calendar,
            pricingResolver: LocalPricingResolver(autoPriceLocalModels: true)
        )
        let month = snapshot.period(.month)

        XCTAssertTrue(month.hasPricedUsage)
        XCTAssertFalse(month.hasPartialCostCoverage)
        XCTAssertEqual(month.unpricedAgentCount, 0)
        XCTAssertNil(SubscriptionSectionView.partialCoverageText(for: month, chinese: false))
        XCTAssertNil(CacheEfficiencyFormatter.partialCoverageNote(month.cacheSummary, chinese: false))

        let dock = DashboardView.dockPeriodCostSummary([:], in: month, calendar: ctx.calendar, chinese: false)
        XCTAssertTrue(dock.isEstimatedAPI)
        XCTAssertFalse(dock.isZero)
        XCTAssertEqual(dock.amount, "$0.00")

        let tooltip = DashboardView.formatDockCostTooltip(
            dock, activePeriod: month, rangeLabel: "Dec 1 – Dec 15", chinese: false
        )
        XCTAssertTrue(tooltip.contains("Est. API Value $0.00"))
        XCTAssertFalse(tooltip.contains("Partial"))
    }

    @MainActor
    func testCustomPricingCardStatusCopy() {
        XCTAssertEqual(
            CustomPricingSectionView.statusBadgeTitle(for: .loaded(count: 3, skippedCount: 0), chinese: false),
            "Active"
        )
        XCTAssertEqual(
            CustomPricingSectionView.statusSubtitle(for: .loaded(count: 3, skippedCount: 0), chinese: false),
            "3 custom rates loaded · custom-pricing.json"
        )
        XCTAssertEqual(
            CustomPricingSectionView.statusBadgeTitle(for: .invalid("Invalid JSON"), chinese: false),
            "Fallback"
        )
        XCTAssertEqual(
            CustomPricingSectionView.statusBadgeTitle(for: .missing, chinese: false),
            "Default"
        )
    }

    @MainActor
    func testStoreAutoPriceToggleReloadAndPortablePreferencesSchemaUnchanged() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appending(component: LocalPricingResolver.fileName, directoryHint: .notDirectory)
        let suiteName = "zmeter.pricing.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suiteName)
        }

        let store = Store(
            defaults: defaults,
            customPricingFileURL: fileURL,
            customPricingDirectoryURL: dir
        )
        XCTAssertTrue(store.autoPriceLocalModels)
        XCTAssertEqual(store.localPricingResolver.overlayStatus, .missing)

        try Data(#"{"ollama/qwen3": {"input": 0, "output": 0}}"#.utf8).write(to: fileURL)
        store.reloadCustomPricing()
        let deadline = Date().addingTimeInterval(5.0)
        while store.localPricingResolver.overlayStatus != .loaded(count: 1, skippedCount: 0), Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        XCTAssertEqual(store.localPricingResolver.overlayStatus, .loaded(count: 1, skippedCount: 0))

        store.setAutoPriceLocalModels(false)
        XCTAssertFalse(store.autoPriceLocalModels)
        XCTAssertFalse(LocalPricingPersistence.loadAutoPriceLocalModels(from: defaults))

        XCTAssertEqual(PortablePreferencesBundle.currentSchemaVersion, 1)
        let bundle = PortablePreferencesStore.exportBundle(from: defaults)
        let encoded = try PortablePreferencesStore.encode(bundle)
        let decoded = try PortablePreferencesStore.decode(from: encoded)
        XCTAssertEqual(decoded.schemaVersion, 1)
    }
}
