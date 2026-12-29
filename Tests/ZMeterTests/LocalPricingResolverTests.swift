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

        let month = SnapshotBuilder.build(from: graph, now: ctx.now, calendar: ctx.calendar).period(.month)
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
          "claude-sonnet-4": { "input": 4.0, "output": 20.0, "cacheRead": 0.4, "cacheWrite": 5.0 },
          "anthropic/claude-sonnet-4": { "input": 10.0, "output": 30.0, "cacheRead": 1.0, "cacheWrite": 12.0 }
        }
        """
        try Data(payload.utf8).write(to: fileURL)

        let resolver = LocalPricingResolver.load(from: fileURL, allowedDirectory: dir)
        XCTAssertEqual(resolver.overlayStatus, .loaded(count: 2, skippedCount: 0))

        let tokens = GraphJSON.TokenBreakdown(
            input: 1_000_000, output: 1_000_000, cacheRead: 1_000_000, cacheWrite: 1_000_000, reasoning: 0
        )
        let providerRow = GraphJSON.ClientRow(
            client: "claude", modelId: "claude-sonnet-4", providerId: "anthropic", tokens: tokens, cost: 99.0
        )
        let bareRow = GraphJSON.ClientRow(
            client: "claude", modelId: "claude-sonnet-4", providerId: nil, tokens: tokens, cost: 99.0
        )

        XCTAssertEqual(try XCTUnwrap(resolver.resolveCostUSD(for: providerRow)), 53.0, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(resolver.resolveCostUSD(for: bareRow)), 29.4, accuracy: 0.0001)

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

    func testMissingMalformedAndNegativeOverlaysDegradeCleanly() throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appending(component: LocalPricingResolver.fileName, directoryHint: .notDirectory)

        let missing = LocalPricingResolver.load(from: fileURL, allowedDirectory: dir)
        XCTAssertEqual(missing.overlayStatus, .missing)
        XCTAssertTrue(missing.customRates.isEmpty)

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
    }

    func testOutOfDirectoryAndSymlinkedOverlaysAreRejected() throws {
        let dir = try makeTempDirectory()
        let outsideDir = try makeTempDirectory()
        let fileURL = dir.appending(component: LocalPricingResolver.fileName, directoryHint: .notDirectory)
        let outsideFile = outsideDir.appending(component: LocalPricingResolver.fileName, directoryHint: .notDirectory)
        try Data(#"{"good-free": {"input": 1, "output": 1}}"#.utf8).write(to: outsideFile)

        let rejectedOutside = LocalPricingResolver.load(from: outsideFile, allowedDirectory: dir)
        XCTAssertTrue(rejectedOutside.overlayStatus.isInvalid)
        XCTAssertTrue(rejectedOutside.customRates.isEmpty)

        try FileManager.default.createSymbolicLink(at: fileURL, withDestinationURL: outsideFile)
        let rejectedSymlink = LocalPricingResolver.load(from: fileURL, allowedDirectory: dir)
        XCTAssertTrue(rejectedSymlink.overlayStatus.isInvalid)
        XCTAssertTrue(rejectedSymlink.customRates.isEmpty)
    }
}
