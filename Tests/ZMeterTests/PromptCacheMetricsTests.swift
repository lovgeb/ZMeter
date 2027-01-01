import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore
import ZMeterShared

private enum PromptCacheTestFixtures {
    static let calendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        return cal
    }()

    /// Fixed midday UTC anchor to avoid midnight flakiness.
    static var midday: Date {
        DateComponents(
            calendar: calendar,
            timeZone: calendar.timeZone,
            year: 2026,
            month: 12,
            day: 23,
            hour: 12
        ).date ?? Date(timeIntervalSince1970: 1_798_027_200)
    }

    static var pricedClaudeRow: GraphJSON.ClientRow {
        GraphJSON.ClientRow(
            client: "claude",
            modelId: "claude-sonnet-4",
            tokens: GraphJSON.TokenBreakdown(
                input: 1_000_000,
                output: 1_000_000,
                cacheRead: 10_000_000,
                cacheWrite: 1_000_000,
                reasoning: 0
            ),
            cost: 24.75
        )
    }

    static func dayPeriod(clients: [GraphJSON.ClientRow]) -> PeriodSnapshot {
        let totalTokens = clients.reduce(0) { $0 + $1.tokens.total }
        let snapshot = SnapshotBuilder.build(
            from: GraphJSON(
                summary: GraphJSON.Summary(totalTokens: totalTokens),
                contributions: [
                    GraphJSON.Contribution(
                        date: "2026-12-23",
                        totals: GraphJSON.Totals(tokens: totalTokens, messages: 50),
                        clients: clients
                    )
                ]
            ),
            now: midday,
            calendar: calendar
        )
        return snapshot.period(.day)
    }
}

final class PromptCacheMetricsTests: XCTestCase {
    func testHitRateCalculationAndZeroInputEdgeCases() throws {
        XCTAssertNil(PromptCacheMetrics.hitRate(input: 0, cacheRead: 0, cacheWrite: 0))

        let zeroRead = try XCTUnwrap(PromptCacheMetrics.hitRate(input: 500, cacheRead: 0, cacheWrite: 100))
        XCTAssertEqual(zeroRead, 0.0, accuracy: 1e-9)

        let fullHit = try XCTUnwrap(PromptCacheMetrics.hitRate(input: 0, cacheRead: 1000, cacheWrite: 0))
        XCTAssertEqual(fullHit, 1.0, accuracy: 1e-9)

        let mixed = try XCTUnwrap(PromptCacheMetrics.hitRate(input: 40, cacheRead: 910, cacheWrite: 50))
        XCTAssertEqual(mixed, 0.91, accuracy: 1e-9)

        XCTAssertNil(PromptCacheMetrics.hitRate(input: -10, cacheRead: -5, cacheWrite: -1))
    }

    func testSavingsEstimationAnthropicOpenAIAndGoogleFamilies() throws {
        let claudeTokens = PromptCacheTestFixtures.pricedClaudeRow.tokens
        let claudeEst = try XCTUnwrap(PromptCacheMetrics.estimateSavings(
            canonicalModel: "claude-sonnet-4-6",
            tokens: claudeTokens,
            costUSD: 24.75
        ))
        XCTAssertEqual(claudeEst.savingsUSD, 26.25, accuracy: 0.01)
        XCTAssertEqual(claudeEst.pricedCacheTokens, 10_000_000)

        let codexTokens = GraphJSON.TokenBreakdown(
            input: 1_000_000,
            output: 500_000,
            cacheRead: 9_000_000,
            cacheWrite: 0,
            reasoning: 0
        )
        let codexEst = try XCTUnwrap(PromptCacheMetrics.estimateSavings(
            canonicalModel: "gpt-5.4",
            tokens: codexTokens,
            costUSD: 5.90
        ))
        XCTAssertEqual(codexEst.savingsUSD, 8.10, accuracy: 0.01)
        XCTAssertEqual(codexEst.pricedCacheTokens, 9_000_000)

        let geminiEst = try XCTUnwrap(PromptCacheMetrics.estimateSavings(
            canonicalModel: "gemini-2.5-pro",
            tokens: codexTokens,
            costUSD: 5.90
        ))
        XCTAssertEqual(geminiEst.savingsUSD, 8.10, accuracy: 0.01)
        XCTAssertEqual(geminiEst.pricedCacheTokens, 9_000_000)
    }

    func testSavingsEstimationNeverFabricatesForUnpricedOrUnknownModels() {
        let tokens = GraphJSON.TokenBreakdown(
            input: 500_000,
            output: 200_000,
            cacheRead: 5_000_000,
            cacheWrite: 100_000,
            reasoning: 0
        )
        XCTAssertNil(PromptCacheMetrics.estimateSavings(
            canonicalModel: "claude-sonnet-4",
            tokens: tokens,
            costUSD: nil
        ))
        XCTAssertNil(PromptCacheMetrics.estimateSavings(canonicalModel: "claude-sonnet-4", tokens: tokens, costUSD: 0))
        XCTAssertNil(PromptCacheMetrics.estimateSavings(canonicalModel: "glm-5", tokens: tokens, costUSD: 12.0))
        XCTAssertNil(PromptCacheMetrics.estimateSavings(canonicalModel: "deepseek-v4", tokens: tokens, costUSD: 8.5))

        let noCache = GraphJSON.TokenBreakdown(
            input: 500_000, output: 200_000, cacheRead: 0, cacheWrite: 100_000, reasoning: 0
        )
        XCTAssertNil(PromptCacheMetrics.estimateSavings(
            canonicalModel: "claude-sonnet-4",
            tokens: noCache,
            costUSD: 5.0
        ))
    }

    func testSavingsEstimationClampsNegativeNetSavingsToZero() {
        let writeHeavy = GraphJSON.TokenBreakdown(
            input: 100_000,
            output: 100_000,
            cacheRead: 10000,
            cacheWrite: 2_000_000,
            reasoning: 0
        )
        let estimate = PromptCacheMetrics.estimateSavings(
            canonicalModel: "claude-sonnet-4",
            tokens: writeHeavy,
            costUSD: 10.0
        )
        XCTAssertEqual(estimate?.savingsUSD, 0)
        XCTAssertEqual(estimate?.pricedCacheTokens, 10000)
    }

    func testSnapshotBuilderTracksPartialCoverageAcrossPricedAndUnpricedAgents() throws {
        let pricedRow = PromptCacheTestFixtures.pricedClaudeRow
        let unpricedLocalRow = GraphJSON.ClientRow(
            client: "autoclaw",
            modelId: "claude-sonnet-4",
            tokens: GraphJSON.TokenBreakdown(
                input: 200_000, output: 100_000, cacheRead: 2_000_000, cacheWrite: 200_000, reasoning: 0
            ),
            cost: nil
        )
        let totalTokens = pricedRow.tokens.total + unpricedLocalRow.tokens.total
        let contribution = GraphJSON.Contribution(
            date: "2026-12-23",
            totals: GraphJSON.Totals(tokens: totalTokens, messages: 40),
            clients: [pricedRow, unpricedLocalRow]
        )
        let snapshot = SnapshotBuilder.build(
            from: GraphJSON(summary: GraphJSON.Summary(totalTokens: totalTokens), contributions: [contribution]),
            now: PromptCacheTestFixtures.midday,
            calendar: PromptCacheTestFixtures.calendar
        )

        let dayPeriod = snapshot.period(.day)
        XCTAssertEqual(dayPeriod.bucket.cacheWrite, 1_200_000)
        XCTAssertEqual(dayPeriod.bucket.pricedCacheTokens, 10_000_000)
        XCTAssertEqual(dayPeriod.estimatedCacheSavingsUSD, 26.25, accuracy: 0.01)
        XCTAssertTrue(dayPeriod.hasEstimatedCacheSavings)
        XCTAssertTrue(dayPeriod.hasPartialCacheSavingsCoverage)
        XCTAssertEqual(dayPeriod.unpricedAgentCount, 1)
        XCTAssertEqual(try XCTUnwrap(dayPeriod.cacheHitRate), 12.0 / 14.4, accuracy: 1e-6)

        let claudeAgent = try XCTUnwrap(snapshot.agentByID["claude"])
        XCTAssertEqual(claudeAgent.today.cacheWrite, 1_000_000)
        XCTAssertEqual(claudeAgent.models.first?.cacheWrite, 1_000_000)
        XCTAssertEqual(claudeAgent.today.estimatedCacheSavingsUSD, 26.25, accuracy: 0.01)
    }

    func testPerAgentCacheSummaryPricedAndUnpricedSingleAgent() throws {
        let unpricedLocal = GraphJSON.ClientRow(
            client: "autoclaw", modelId: "claude-sonnet-4",
            tokens: GraphJSON.TokenBreakdown(
                input: 200_000, output: 100_000, cacheRead: 2_000_000, cacheWrite: 200_000, reasoning: 0
            ),
            cost: nil
        )
        let dayPeriod = PromptCacheTestFixtures.dayPeriod(
            clients: [PromptCacheTestFixtures.pricedClaudeRow, unpricedLocal]
        )

        let claudeSummary = dayPeriod.cacheSummary(forAgent: "claude")
        XCTAssertTrue(claudeSummary.shouldDisplay)
        XCTAssertEqual(claudeSummary.cacheRead, 10_000_000)
        XCTAssertEqual(claudeSummary.cacheWrite, 1_000_000)
        XCTAssertEqual(claudeSummary.freshInput, 1_000_000)
        XCTAssertEqual(try XCTUnwrap(claudeSummary.hitRate), 10.0 / 12.0, accuracy: 1e-6)
        XCTAssertEqual(claudeSummary.estimatedSavingsUSD, 26.25, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(claudeSummary.savingsPercent), 26.25 / (24.75 + 26.25) * 100.0, accuracy: 0.05)
        XCTAssertEqual(claudeSummary.pricedCacheTokens, 10_000_000)
        XCTAssertFalse(claudeSummary.hasPartialCoverage)
        XCTAssertEqual(claudeSummary.unpricedAgentCount, 0)

        let localSummary = dayPeriod.cacheSummary(forAgent: "autoclaw")
        XCTAssertTrue(localSummary.shouldDisplay)
        XCTAssertEqual(localSummary.cacheRead, 2_000_000)
        XCTAssertEqual(localSummary.cacheWrite, 200_000)
        XCTAssertEqual(localSummary.freshInput, 200_000)
        XCTAssertEqual(try XCTUnwrap(localSummary.hitRate), 2.0 / 2.4, accuracy: 1e-6)
        XCTAssertEqual(localSummary.estimatedSavingsUSD, 0)
        XCTAssertNil(localSummary.savingsPercent)
        XCTAssertEqual(localSummary.pricedCacheTokens, 0)
        XCTAssertTrue(localSummary.hasPartialCoverage)
        XCTAssertEqual(localSummary.unpricedAgentCount, 1)
    }

    func testPerAgentCacheSummaryMixedPartialZeroCacheAndMissing() {
        let zeroCacheAgent = GraphJSON.ClientRow(
            client: "codex", modelId: "gpt-5.4",
            tokens: GraphJSON.TokenBreakdown(
                input: 500_000, output: 200_000, cacheRead: 0, cacheWrite: 0, reasoning: 0
            ),
            cost: 4.50
        )
        let mixedPriced = GraphJSON.ClientRow(
            client: "omp", modelId: "claude-sonnet-4",
            tokens: GraphJSON.TokenBreakdown(
                input: 500_000, output: 500_000, cacheRead: 5_000_000, cacheWrite: 500_000, reasoning: 0
            ),
            cost: 12.375
        )
        let mixedUnpriced = GraphJSON.ClientRow(
            client: "omp", modelId: "glm-5",
            tokens: GraphJSON.TokenBreakdown(
                input: 100_000, output: 50000, cacheRead: 1_000_000, cacheWrite: 0, reasoning: 0
            ),
            cost: nil
        )
        let dayPeriod = PromptCacheTestFixtures.dayPeriod(clients: [zeroCacheAgent, mixedPriced, mixedUnpriced])

        let mixedSummary = dayPeriod.cacheSummary(forAgent: "omp")
        XCTAssertTrue(mixedSummary.shouldDisplay)
        XCTAssertTrue(mixedSummary.hasEstimatedSavings)
        XCTAssertTrue(mixedSummary.hasPartialCoverage)
        XCTAssertEqual(mixedSummary.unpricedAgentCount, 0)

        let zeroCacheSummary = dayPeriod.cacheSummary(forAgent: "codex")
        XCTAssertFalse(zeroCacheSummary.shouldDisplay)
        XCTAssertEqual(zeroCacheSummary.cacheRead, 0)
        XCTAssertEqual(zeroCacheSummary.estimatedSavingsUSD, 0)
        XCTAssertEqual(zeroCacheSummary.unpricedAgentCount, 0)

        let missingSummary = dayPeriod.cacheSummary(forAgent: "nonexistent")
        XCTAssertFalse(missingSummary.shouldDisplay)
        XCTAssertNil(missingSummary.hitRate)
        XCTAssertNil(missingSummary.savingsPercent)
        XCTAssertFalse(missingSummary.hasPartialCoverage)
        XCTAssertEqual(missingSummary.unpricedAgentCount, 0)
    }

    func testBackwardCompatibleDecodingOfLegacyBucketAndAgentModelRow() throws {
        let legacyBucketJSON = """
        {
            "tokens": 1250000, "messages": 42, "input": 300000, "output": 150000,
            "cacheRead": 800000, "reasoning": 0, "estimatedCostUSD": 12.5, "pricedTokens": 1250000
        }
        """
        let bucket = try JSONDecoder().decode(Bucket.self, from: Data(legacyBucketJSON.utf8))
        XCTAssertEqual(bucket.cacheWrite, 0)
        XCTAssertEqual(bucket.estimatedCacheSavingsUSD, 0)
        XCTAssertEqual(bucket.pricedCacheTokens, 0)
        XCTAssertEqual(try XCTUnwrap(bucket.cacheHitRate), 800_000.0 / 1_100_000.0, accuracy: 1e-9)

        let legacyRowJSON = """
        {"model": "claude-sonnet-4", "tokens": 1250000, "input": 300000, "output": 150000, "cacheRead": 800000}
        """
        let row = try JSONDecoder().decode(AgentModelRow.self, from: Data(legacyRowJSON.utf8))
        XCTAssertEqual(row.model, "claude-sonnet-4")
        XCTAssertEqual(row.cacheWrite, 0)
        XCTAssertEqual(row.estimatedCostUSD, 0)
    }
}

final class PromptCacheFormattingTests: XCTestCase {
    func testCacheEfficiencyStripFormattingEnglishChineseAndEmpty() {
        let summary = PromptCacheSummary(
            cacheRead: 12_100_000,
            cacheWrite: 1_200_000,
            freshInput: 100_000,
            hitRate: 0.91,
            estimatedSavingsUSD: 42.10,
            savingsPercent: 64.0,
            pricedCacheTokens: 10_000_000,
            hasPartialCoverage: true,
            unpricedAgentCount: 1
        )
        XCTAssertEqual(CacheEfficiencyFormatter.hitRateLabel(summary, chinese: false), "91% cache hit")
        XCTAssertEqual(CacheEfficiencyFormatter.hitRateLabel(summary, chinese: true), "91% 缓存命中")
        XCTAssertEqual(CacheEfficiencyFormatter.savingsLabel(summary, chinese: false), "Saved $42.10 (64%)")
        XCTAssertEqual(CacheEfficiencyFormatter.savingsLabel(summary, chinese: true), "已省 $42.10 (64%)")

        let enTooltip = CacheEfficiencyFormatter.tooltip(summary, chinese: false)
        XCTAssertTrue(enTooltip.contains("91% cache hit · Saved $42.10 (64%)"))
        XCTAssertTrue(enTooltip.contains("Read 12.1M · Written 1.2M · Fresh 100.0K"))
        XCTAssertTrue(enTooltip.contains("Partial savings estimate (1 local agent unpriced)"))

        let zhTooltip = CacheEfficiencyFormatter.tooltip(summary, chinese: true)
        XCTAssertTrue(zhTooltip.contains("91% 缓存命中 · 已省 $42.10 (64%)"))
        XCTAssertTrue(zhTooltip.contains("读取 12.1M · 写入 1.2M · 新输入 100.0K"))
        XCTAssertTrue(zhTooltip.contains("部分节省估算（1 个本地 Agent 无定价）"))

        let emptySummary = PromptCacheSummary(
            cacheRead: 0, cacheWrite: 0, freshInput: 500, hitRate: 0.0,
            estimatedSavingsUSD: 0, savingsPercent: nil, pricedCacheTokens: 0, hasPartialCoverage: false
        )
        XCTAssertFalse(emptySummary.shouldDisplay)
        XCTAssertNil(CacheEfficiencyFormatter.hitRateLabel(emptySummary, chinese: false))
        XCTAssertNil(CacheEfficiencyFormatter.savingsLabel(emptySummary, chinese: false))
    }

    func testScopedHitRateAndTooltipFormattingEnglishAndChinese() {
        let pricedSummary = PromptCacheSummary(
            cacheRead: 10_000_000, cacheWrite: 1_000_000, freshInput: 600_000, hitRate: 0.86,
            estimatedSavingsUSD: 14.20, savingsPercent: 46.0, pricedCacheTokens: 10_000_000,
            hasPartialCoverage: false, unpricedAgentCount: 0
        )
        XCTAssertEqual(
            CacheEfficiencyFormatter.hitRateLabel(pricedSummary, scopeLabel: "Claude Code", chinese: false),
            "Claude Code · 86% cache hit"
        )
        XCTAssertEqual(
            CacheEfficiencyFormatter.hitRateLabel(pricedSummary, scopeLabel: "Claude Code", chinese: true),
            "Claude Code · 86% 缓存命中"
        )
        XCTAssertEqual(
            CacheEfficiencyFormatter.hitRateLabel(pricedSummary, scopeLabel: "   ", chinese: false),
            "86% cache hit"
        )
        XCTAssertNil(CacheEfficiencyFormatter.partialCoverageNote(pricedSummary, chinese: false))

        let enTooltip = CacheEfficiencyFormatter.tooltip(pricedSummary, scopeLabel: "Claude Code", chinese: false)
        XCTAssertTrue(enTooltip.hasPrefix("Claude Code · 86% cache hit · Saved $14.20 (46%)\n"))
        XCTAssertTrue(enTooltip.contains("Read 10.0M · Written 1.0M · Fresh 600.0K"))

        let zhTooltip = CacheEfficiencyFormatter.tooltip(pricedSummary, scopeLabel: "Claude Code", chinese: true)
        XCTAssertTrue(zhTooltip.hasPrefix("Claude Code · 86% 缓存命中 · 已省 $14.20 (46%)\n"))
        XCTAssertTrue(zhTooltip.contains("读取 10.0M · 写入 1.0M · 新输入 600.0K"))
    }

    func testUnpricedSingleAgentPartialCoverageFormatting() {
        let unpricedLocalSummary = PromptCacheSummary(
            cacheRead: 2_000_000, cacheWrite: 200_000, freshInput: 200_000, hitRate: 2.0 / 2.4,
            estimatedSavingsUSD: 0, savingsPercent: nil, pricedCacheTokens: 0,
            hasPartialCoverage: true, unpricedAgentCount: 1
        )
        XCTAssertNil(CacheEfficiencyFormatter.savingsLabel(unpricedLocalSummary, chinese: false))
        XCTAssertEqual(
            CacheEfficiencyFormatter.tokenDetailLabel(unpricedLocalSummary, chinese: false),
            "2.0M read · 200.0K written"
        )
        XCTAssertEqual(
            CacheEfficiencyFormatter.partialCoverageNote(unpricedLocalSummary, chinese: false),
            "Partial savings estimate (1 local agent unpriced)"
        )
        XCTAssertEqual(
            CacheEfficiencyFormatter.partialCoverageNote(unpricedLocalSummary, chinese: true),
            "部分节省估算（1 个本地 Agent 无定价）"
        )
        let localTooltip = CacheEfficiencyFormatter.tooltip(
            unpricedLocalSummary, scopeLabel: "AutoClaw", chinese: false
        )
        XCTAssertTrue(localTooltip.hasPrefix("AutoClaw · 83% cache hit\n"))
        XCTAssertTrue(localTooltip.contains("Read 2.0M · Written 200.0K · Fresh 200.0K"))
        XCTAssertTrue(localTooltip.contains("Partial savings estimate (1 local agent unpriced)"))
    }

    @MainActor
    func testSubscriptionSavingsSublineFormatting() throws {
        let period = PromptCacheTestFixtures.dayPeriod(clients: [PromptCacheTestFixtures.pricedClaudeRow])
        let fullEN = try XCTUnwrap(SubscriptionSectionView.cacheSavingsSubline(for: period, chinese: false))
        XCTAssertEqual(fullEN, "Saved $26.25 (51%) from prompt cache")
        let compactEN = try XCTUnwrap(
            SubscriptionSectionView.cacheSavingsSubline(for: period, compact: true, chinese: false)
        )
        XCTAssertEqual(compactEN, "Saved $26.25 (51%)")
    }
}
