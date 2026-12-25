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
    func testCLIUsageTextAndJSONIncludeCacheMetricsAndHideWhenEmpty() throws {
        let richToday = Bucket(
            tokens: 14_400_000,
            messages: 50,
            input: 1_200_000,
            output: 1_000_000,
            cacheRead: 11_000_000,
            cacheWrite: 1_200_000,
            estimatedCostUSD: 23.70,
            pricedTokens: 14_400_000,
            estimatedCacheSavingsUSD: 42.10,
            pricedCacheTokens: 11_000_000
        )
        let richSnapshot = CachedSnapshot(
            generatedAt: PromptCacheTestFixtures.midday,
            activeDays: 1,
            today: richToday,
            week: richToday,
            month: richToday,
            all: richToday
        )

        let usageText = CLIFormatter.formatUsageText(richSnapshot, stale: false, ageSeconds: 5)
        XCTAssertTrue(usageText.contains("cacheW 1.2M"))
        XCTAssertTrue(usageText.contains("Cache: 82% hit (11.0M read · 1.2M written) · Saved $42.10 (64%)"))

        let usageJSON = try CLIFormatter.formatUsageJSON(richSnapshot, stale: false, ageSeconds: 5)
        let jsonObject = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(usageJSON.utf8)) as? [String: Any])
        let todayDict = try XCTUnwrap(jsonObject["today"] as? [String: Any])
        XCTAssertEqual(todayDict["cacheWrite"] as? Int, 1_200_000)
        XCTAssertEqual(try XCTUnwrap(todayDict["cacheHitRate"] as? Double), 11.0 / 13.4, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(todayDict["estimatedCacheSavingsUSD"] as? Double), 42.10, accuracy: 1e-6)
        XCTAssertEqual(todayDict["hasPartialCacheSavingsCoverage"] as? Bool, false)

        let emptySnapshot = CachedSnapshot(
            generatedAt: PromptCacheTestFixtures.midday,
            activeDays: 1,
            today: Bucket(tokens: 1000, messages: 2, input: 600, output: 400, cacheRead: 0)
        )
        let emptyText = CLIFormatter.formatUsageText(emptySnapshot, stale: false, ageSeconds: 5)
        XCTAssertFalse(emptyText.contains("Cache:"))
        XCTAssertFalse(emptyText.contains("NaN"))
        XCTAssertFalse(emptyText.contains("$0.00"))
    }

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

    @MainActor
    func testSubscriptionSavingsSublineFormatting() throws {
        let row = PromptCacheTestFixtures.pricedClaudeRow
        let snapshot = SnapshotBuilder.build(
            from: GraphJSON(
                summary: GraphJSON.Summary(totalTokens: row.tokens.total),
                contributions: [
                    GraphJSON.Contribution(
                        date: "2026-12-23",
                        totals: GraphJSON.Totals(tokens: row.tokens.total, messages: 10),
                        clients: [row]
                    )
                ]
            ),
            now: PromptCacheTestFixtures.midday,
            calendar: PromptCacheTestFixtures.calendar
        )
        let fullEN = try XCTUnwrap(
            SubscriptionSectionView.cacheSavingsSubline(for: snapshot.period(.day), chinese: false)
        )
        XCTAssertEqual(fullEN, "Saved $26.25 (51%) from prompt cache")
        let compactEN = try XCTUnwrap(
            SubscriptionSectionView.cacheSavingsSubline(for: snapshot.period(.day), compact: true, chinese: false)
        )
        XCTAssertEqual(compactEN, "Saved $26.25 (51%)")
    }
}
