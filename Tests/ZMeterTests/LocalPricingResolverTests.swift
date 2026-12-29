import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class LocalPricingResolverTests: XCTestCase {
    private func makeUTCContext() throws -> (calendar: Calendar, now: Date) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 12)))
        return (calendar, now)
    }

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-pricing-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    func testClientRowValidCostUSDAcceptsZeroAndRejectsInvalidValues() {
        let tokens = GraphJSON.TokenBreakdown(input: 1000, output: 500, cacheRead: 0, cacheWrite: 0, reasoning: 0)
        let zeroRow = GraphJSON.ClientRow(client: "ollama", modelId: "qwen3-coder", tokens: tokens, cost: 0.0)
        let positiveRow = GraphJSON.ClientRow(client: "claude", modelId: "claude-sonnet-4", tokens: tokens, cost: 1.25)
        let negativeRow = GraphJSON.ClientRow(client: "claude", modelId: "claude-sonnet-4", tokens: tokens, cost: -0.5)
        let nanRow = GraphJSON.ClientRow(client: "claude", modelId: "claude-sonnet-4", tokens: tokens, cost: .nan)
        let infRow = GraphJSON.ClientRow(client: "claude", modelId: "claude-sonnet-4", tokens: tokens, cost: .infinity)
        let nilRow = GraphJSON.ClientRow(client: "claude", modelId: "claude-sonnet-4", tokens: tokens, cost: nil)

        XCTAssertEqual(zeroRow.validCostUSD, 0.0)
        XCTAssertEqual(positiveRow.validCostUSD, 1.25)
        XCTAssertNil(negativeRow.validCostUSD)
        XCTAssertNil(nanRow.validCostUSD)
        XCTAssertNil(infRow.validCostUSD)
        XCTAssertNil(nilRow.validCostUSD)
    }

    func testZeroCostRowCountsAsPricedTokensWithoutPartialCoverageOrFabricatedCacheSavings() throws {
        let ctx = try makeUTCContext()
        let paidRow = GraphJSON.ClientRow(
            client: "claude",
            modelId: "claude-sonnet-4",
            tokens: GraphJSON.TokenBreakdown(
                input: 1_000_000, output: 200_000, cacheRead: 0, cacheWrite: 0, reasoning: 0
            ),
            cost: 6.0
        )
        let zeroLocalRow = GraphJSON.ClientRow(
            client: "opencode",
            modelId: "qwen3-coder",
            providerId: "ollama",
            tokens: GraphJSON.TokenBreakdown(
                input: 500_000, output: 100_000, cacheRead: 400_000, cacheWrite: 0, reasoning: 0
            ),
            cost: 0.0
        )
        let totalTokens = paidRow.tokens.total + zeroLocalRow.tokens.total
        let graph = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: totalTokens),
            contributions: [
                GraphJSON.Contribution(
                    date: "2026-12-15",
                    totals: GraphJSON.Totals(tokens: totalTokens, messages: 12),
                    clients: [paidRow, zeroLocalRow]
                )
            ]
        )

        let snapshot = SnapshotBuilder.build(from: graph, now: ctx.now, calendar: ctx.calendar)
        let month = snapshot.period(.month)

        XCTAssertEqual(month.estimatedCostUSD, 6.0, accuracy: 0.0001)
        XCTAssertEqual(month.pricedTokens, totalTokens)
        XCTAssertEqual(month.unpricedTokens, 0)
        XCTAssertEqual(month.unpricedAgentCount, 0)
        XCTAssertFalse(month.hasPartialCostCoverage)
        XCTAssertTrue(month.hasPricedUsage)
        XCTAssertEqual(month.estimatedCacheSavingsUSD, 0.0, accuracy: 0.0001)
        XCTAssertNil(SubscriptionSectionView.partialCoverageText(for: month, chinese: false))
    }

    func testProviderModelPrecedenceOverridesBareModelBundledAndTokscaleRates() throws {
        let ctx = try makeUTCContext()
        let dir = try makeTempDirectory()
        let fileURL = dir.appending(component: LocalPricingResolver.fileName, directoryHint: .notDirectory)
        let payload = """
        {
          "claude-sonnet-4": {
            "input": 4.0,
            "output": 20.0,
            "cacheRead": 0.4,
            "cacheWrite": 5.0
          },
          "anthropic/claude-sonnet-4": {
            "input": 10.0,
            "output": 30.0,
            "cacheRead": 1.0,
            "cacheWrite": 12.0
          }
        }
        """
        try Data(payload.utf8).write(to: fileURL)

        let resolver = LocalPricingResolver.load(from: fileURL, allowedDirectory: dir)
        XCTAssertEqual(resolver.overlayStatus, .loaded(count: 2, skippedCount: 0))

        let tokens = GraphJSON.TokenBreakdown(
            input: 1_000_000, output: 1_000_000, cacheRead: 1_000_000, cacheWrite: 1_000_000, reasoning: 0
        )
        let providerRow = GraphJSON.ClientRow(
            client: "claude",
            modelId: "claude-sonnet-4",
            providerId: "anthropic",
            tokens: tokens,
            cost: 99.0
        )
        let bareRow = GraphJSON.ClientRow(
            client: "claude",
            modelId: "claude-sonnet-4",
            providerId: nil,
            tokens: tokens,
            cost: 99.0
        )

        let providerCost = try XCTUnwrap(resolver.resolveCostUSD(for: providerRow))
        let bareCost = try XCTUnwrap(resolver.resolveCostUSD(for: bareRow))
        // provider/model: 10 + 30 + 1 + 12 = 53.0 (overrides bare model AND tokscale 99.0)
        XCTAssertEqual(providerCost, 53.0, accuracy: 0.0001)
        // bare model: 4 + 20 + 0.4 + 5 = 29.4 (overrides tokscale 99.0)
        XCTAssertEqual(bareCost, 29.4, accuracy: 0.0001)

        let graph = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: tokens.total),
            contributions: [
                GraphJSON.Contribution(
                    date: "2026-12-15",
                    totals: GraphJSON.Totals(tokens: tokens.total, messages: 2),
                    clients: [providerRow]
                )
            ]
        )
        let snapshot = SnapshotBuilder.build(
            from: graph,
            now: ctx.now,
            calendar: ctx.calendar,
            pricingResolver: resolver
        )
        XCTAssertEqual(snapshot.period(.month).estimatedCostUSD, 53.0, accuracy: 0.0001)
    }

    func testAllFourLocalReadersResolveFromOverlayZeroRulesAndBundledFallback() throws {
        let ctx = try makeUTCContext()
        let dir = try makeTempDirectory()
        let fileURL = dir.appending(component: LocalPricingResolver.fileName, directoryHint: .notDirectory)
        let payload = """
        {
          "autoclaw/custom-relay-model": {
            "input": 2.0,
            "output": 8.0,
            "cacheRead": 0.2,
            "cacheWrite": 0
          }
        }
        """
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
        // autoclaw (custom): 2 + 8 = 10.0
        XCTAssertEqual(month.estimatedCostUSD(forAgent: SnapshotBuilder.autoclawID), 10.0, accuracy: 0.0001)
        // deveco (bundled glm-4.7): 0.60 + 2.20 = 2.80
        XCTAssertEqual(month.estimatedCostUSD(forAgent: SnapshotBuilder.devecoID), 2.80, accuracy: 0.0001)
        // t3 (auto $0 qwen3-coder): 0.0
        XCTAssertEqual(month.estimatedCostUSD(forAgent: SnapshotBuilder.t3ID), 0.0, accuracy: 0.0001)
        // antigravity (bundled gemini-2.5-pro): 1.25 + 10.0 = 11.25
        XCTAssertEqual(month.estimatedCostUSD(forAgent: SnapshotBuilder.antigravityID), 11.25, accuracy: 0.0001)

        XCTAssertEqual(month.estimatedCostUSD, 24.05, accuracy: 0.0001)
        XCTAssertEqual(month.unpricedAgentCount, 0)
        XCTAssertFalse(month.hasPartialCostCoverage)
        XCTAssertNil(SubscriptionSectionView.partialCoverageText(for: month, chinese: false))

        // Rebuilding historical period snapshots preserves resolved costs.
        let rebuilt = SnapshotBuilder.buildPeriodSnapshot(
            period: .month,
            offset: 0,
            days: snapshot.dailyContributions,
            now: ctx.now,
            calendar: ctx.calendar
        )
        XCTAssertEqual(rebuilt.estimatedCostUSD, 24.05, accuracy: 0.0001)
        XCTAssertEqual(rebuilt.unpricedAgentCount, 0)
        XCTAssertFalse(rebuilt.hasPartialCostCoverage)
    }

    func testAutoZeroLocalRulesForProvidersOpenWeightsAndToggleOff() {
        let tokens = GraphJSON.TokenBreakdown(
            input: 500_000, output: 100_000, cacheRead: 0, cacheWrite: 0, reasoning: 0
        )
        let enabledResolver = LocalPricingResolver(autoPriceLocalModels: true)
        let disabledResolver = LocalPricingResolver(autoPriceLocalModels: false)

        let localRows: [GraphJSON.ClientRow] = [
            GraphJSON.ClientRow(client: "opencode", modelId: "custom-model", providerId: "ollama", tokens: tokens),
            GraphJSON.ClientRow(client: "cline", modelId: "custom-model", providerId: "ollama_launch", tokens: tokens),
            GraphJSON.ClientRow(client: "cline", modelId: "custom-model", providerId: "lmstudio", tokens: tokens),
            GraphJSON.ClientRow(client: "cline", modelId: "custom-model", providerId: "llamacpp", tokens: tokens),
            GraphJSON.ClientRow(client: "opencode", modelId: "llama-3.3-70b", providerId: nil, tokens: tokens),
            GraphJSON.ClientRow(client: "opencode", modelId: "gemma-3-27b", providerId: nil, tokens: tokens),
            GraphJSON.ClientRow(client: "opencode", modelId: "mistral-large", providerId: nil, tokens: tokens)
        ]

        for row in localRows {
            XCTAssertEqual(enabledResolver.resolveCostUSD(for: row), 0.0)
            XCTAssertNil(disabledResolver.resolveCostUSD(for: row))
        }
    }

    func testMalformedNegativeSymlinkAndOutOfDirectoryOverlayDegradeCleanly() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appending(component: LocalPricingResolver.fileName, directoryHint: .notDirectory)

        // 1. Missing file degrades cleanly
        let missing = LocalPricingResolver.load(from: fileURL, allowedDirectory: dir)
        XCTAssertEqual(missing.overlayStatus, .missing)
        XCTAssertTrue(missing.customRates.isEmpty)

        // 2. Malformed JSON degrades cleanly to $0 local rules and bundled fallback
        try Data("{ invalid json".utf8).write(to: fileURL)
        let malformed = LocalPricingResolver.load(from: fileURL, allowedDirectory: dir)
        XCTAssertTrue(malformed.overlayStatus.isInvalid)
        let geminiRow = GraphJSON.ClientRow(
            client: "antigravity",
            modelId: "gemini-2.5-pro",
            tokens: GraphJSON.TokenBreakdown(
                input: 1_000_000, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0
            )
        )
        XCTAssertEqual(malformed.resolveCostUSD(for: geminiRow), 1.25)

        // 3. Negative rates are skipped while valid entries remain loaded
        let mixedPayload = """
        {
          "bad-negative": { "input": -1.0, "output": 2.0 },
          "bad-string": { "input": "NaN", "output": 2.0 },
          "good-free": { "input": 0, "output": 0 }
        }
        """
        try Data(mixedPayload.utf8).write(to: fileURL)
        let mixed = LocalPricingResolver.load(from: fileURL, allowedDirectory: dir)
        XCTAssertEqual(mixed.overlayStatus, .loaded(count: 1, skippedCount: 2))
        XCTAssertEqual(mixed.customRates["good-free"], .zero)
        XCTAssertNil(mixed.customRates["bad-negative"])

        // 4. Out-of-directory path is rejected
        let outsideDir = try makeTempDirectory()
        let outsideFile = outsideDir.appending(component: LocalPricingResolver.fileName, directoryHint: .notDirectory)
        try Data(#"{"good-free": {"input": 1, "output": 1}}"#.utf8).write(to: outsideFile)
        let rejectedOutside = LocalPricingResolver.load(from: outsideFile, allowedDirectory: dir)
        XCTAssertTrue(rejectedOutside.overlayStatus.isInvalid)
        XCTAssertTrue(rejectedOutside.customRates.isEmpty)

        // 5. Symlinked file inside directory is rejected by BoundedFileReader (O_NOFOLLOW)
        try FileManager.default.removeItem(at: fileURL)
        try FileManager.default.createSymbolicLink(at: fileURL, withDestinationURL: outsideFile)
        let rejectedSymlink = LocalPricingResolver.load(from: fileURL, allowedDirectory: dir)
        XCTAssertTrue(rejectedSymlink.overlayStatus.isInvalid)
        XCTAssertTrue(rejectedSymlink.customRates.isEmpty)
    }

    @MainActor
    func testZeroCostPricedPeriodUIFormattingAndCustomPricingCardCopy() throws {
        let ctx = try makeUTCContext()
        let ollamaRow = GraphJSON.ClientRow(
            client: "opencode",
            modelId: "qwen3-coder",
            providerId: "ollama",
            tokens: GraphJSON.TokenBreakdown(
                input: 100_000, output: 50_000, cacheRead: 200_000, cacheWrite: 0, reasoning: 0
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

        let dock = DashboardView.dockPeriodCostSummary([:], in: month, calendar: ctx.calendar, chinese: false)
        XCTAssertTrue(dock.isEstimatedAPI)
        XCTAssertFalse(dock.isZero)
        XCTAssertEqual(dock.amount, "$0.00")

        let tooltip = DashboardView.formatDockCostTooltip(
            dock,
            activePeriod: month,
            rangeLabel: "Dec 1 – Dec 15",
            chinese: false
        )
        XCTAssertTrue(tooltip.contains("Est. API Value $0.00"))
        XCTAssertFalse(tooltip.contains("Partial"))

        // CacheEfficiencyFormatter does not emit false partial savings note on $0 local periods.
        XCTAssertNil(CacheEfficiencyFormatter.partialCoverageNote(month.cacheSummary, chinese: false))

        // CustomPricingSectionView status labels.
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
        XCTAssertEqual(store.localPricingResolver.overlayStatus, .loaded(count: 1, skippedCount: 0))

        store.setAutoPriceLocalModels(false)
        XCTAssertFalse(store.autoPriceLocalModels)
        XCTAssertFalse(LocalPricingPersistence.loadAutoPriceLocalModels(from: defaults))

        // PortablePreferencesBundle schema version 1 remains unchanged.
        XCTAssertEqual(PortablePreferencesBundle.currentSchemaVersion, 1)
        let bundle = PortablePreferencesStore.exportBundle(from: defaults)
        let encoded = try PortablePreferencesStore.encode(bundle)
        let decoded = try PortablePreferencesStore.decode(from: encoded)
        XCTAssertEqual(decoded.schemaVersion, 1)
    }
}
