import Foundation
import XCTest
@testable import ZMeterCore

private struct BenchmarkRowSpec {
    let client: String
    let model: String
    let cost: Double?
}

private enum SnapshotOptimizationFixtures {
    static let calendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        return cal
    }()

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

    static let claudeTokens = GraphJSON.TokenBreakdown(
        input: 1_000_000,
        output: 1_000_000,
        cacheRead: 10_000_000,
        cacheWrite: 1_000_000,
        reasoning: 0
    )

    static let codexTokens = GraphJSON.TokenBreakdown(
        input: 1_000_000,
        output: 500_000,
        cacheRead: 9_000_000,
        cacheWrite: 0,
        reasoning: 0
    )

    static let zeroCacheTokens = GraphJSON.TokenBreakdown(
        input: 300_000,
        output: 100_000,
        cacheRead: 0,
        cacheWrite: 50000,
        reasoning: 0
    )

    static let writeHeavyTokens = GraphJSON.TokenBreakdown(
        input: 100_000,
        output: 100_000,
        cacheRead: 10000,
        cacheWrite: 2_000_000,
        reasoning: 0
    )

    static let benchmarkSpecs: [BenchmarkRowSpec] = [
        BenchmarkRowSpec(client: "claude", model: "anthropic/claude-sonnet-4-20250514", cost: 12.50),
        BenchmarkRowSpec(client: "claude", model: "claude-opus-4-6", cost: 24.75),
        BenchmarkRowSpec(client: "codex", model: "openai/gpt-5.4", cost: 5.90),
        BenchmarkRowSpec(client: "codex", model: "o3-mini", cost: 3.20),
        BenchmarkRowSpec(client: "gemini", model: "google/gemini-2.5-pro", cost: 4.80),
        BenchmarkRowSpec(client: "cursor", model: "claude-sonnet-4", cost: 8.10),
        BenchmarkRowSpec(client: "opencode", model: "z-ai/glm-5.3-flash", cost: 2.00),
        BenchmarkRowSpec(client: "autoclaw", model: "claude-sonnet-4", cost: nil),
        BenchmarkRowSpec(client: "codex", model: "gpt-4o", cost: 6.40),
        BenchmarkRowSpec(client: "gemini", model: "gemini-2.0-flash", cost: 1.10),
        BenchmarkRowSpec(client: "claude", model: "claude-haiku-4-5", cost: 1.75),
        BenchmarkRowSpec(client: "cursor", model: "deepseek-v4", cost: 5.00),
        BenchmarkRowSpec(client: "codex", model: "gpt-4.1", cost: 4.25),
        BenchmarkRowSpec(client: "claude", model: "claude-sonnet-4-6", cost: 14.30),
        BenchmarkRowSpec(client: "autoclaw", model: "gpt-5.4", cost: nil)
    ]

    static func makeContribution(
        date: String,
        messages: Int,
        rows: [GraphJSON.ClientRow]
    ) -> GraphJSON.Contribution {
        GraphJSON.Contribution(
            date: date,
            totals: GraphJSON.Totals(tokens: rows.reduce(0) { $0 + $1.tokens.total }, messages: messages),
            clients: rows
        )
    }

    static func edgeCaseContributions() -> [GraphJSON.Contribution] {
        let todayRows: [GraphJSON.ClientRow] = [
            GraphJSON.ClientRow(
                client: "claude",
                modelId: "anthropic/claude-sonnet-4-20250514",
                tokens: claudeTokens,
                cost: 24.75
            ),
            GraphJSON.ClientRow(client: "codex", modelId: "openai/gpt-5.4", tokens: codexTokens, cost: 5.90),
            GraphJSON.ClientRow(client: "autoclaw", modelId: "claude-sonnet-4", tokens: codexTokens, cost: nil),
            GraphJSON.ClientRow(client: "cursor", modelId: "claude-sonnet-4", tokens: codexTokens, cost: 0),
            GraphJSON.ClientRow(client: "cursor", modelId: "claude-sonnet-4", tokens: codexTokens, cost: -4.0),
            GraphJSON.ClientRow(client: "cursor", modelId: "claude-sonnet-4", tokens: codexTokens, cost: .nan),
            GraphJSON.ClientRow(client: "cursor", modelId: "claude-sonnet-4", tokens: codexTokens, cost: .infinity),
            GraphJSON.ClientRow(client: "claude", modelId: "claude-sonnet-4", tokens: zeroCacheTokens, cost: 5.0),
            GraphJSON.ClientRow(client: "opencode", modelId: "z-ai/glm-5.3-flash", tokens: codexTokens, cost: 8.0),
            GraphJSON.ClientRow(client: "claude", modelId: "claude-sonnet-4", tokens: writeHeavyTokens, cost: 10.0)
        ]
        let earlierMonthRows: [GraphJSON.ClientRow] = [
            GraphJSON.ClientRow(client: "gemini", modelId: "google/gemini-2.5-pro", tokens: codexTokens, cost: 5.90)
        ]
        let invalidDateRows: [GraphJSON.ClientRow] = [
            GraphJSON.ClientRow(client: "claude", modelId: "claude-sonnet-4", tokens: codexTokens, cost: 5.0)
        ]

        return [
            makeContribution(date: "2026-12-23", messages: 25, rows: todayRows),
            makeContribution(date: "2026-12-10", messages: 12, rows: earlierMonthRows),
            makeContribution(date: "2026-02-30", messages: 99, rows: invalidDateRows),
            makeContribution(date: "not-a-date", messages: 77, rows: invalidDateRows)
        ]
    }

    static func make365DayFixture() -> GraphJSON {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"

        var contributions: [GraphJSON.Contribution] = []
        contributions.reserveCapacity(365)
        var grandTotal = 0

        for dayOffset in 0 ..< 365 {
            guard let dayDate = calendar.date(byAdding: .day, value: -dayOffset, to: midday) else { continue }
            let rows = makeBenchmarkDayRows()
            let dayTokens = rows.reduce(0) { $0 + $1.tokens.total }
            grandTotal += dayTokens
            contributions.append(GraphJSON.Contribution(
                date: formatter.string(from: dayDate),
                totals: GraphJSON.Totals(tokens: dayTokens, messages: 60),
                clients: rows
            ))
        }

        return GraphJSON(summary: GraphJSON.Summary(totalTokens: grandTotal), contributions: contributions)
    }

    static func makeUnnormalizedDay() -> NormalizedDay {
        let rows = [
            NormalizedClientRow(
                client: "claude",
                canonicalModel: "anthropic/claude-sonnet-4-20250514",
                rawModelId: "anthropic/claude-sonnet-4-20250514",
                providerId: nil,
                tokens: claudeTokens,
                subscriptionSource: "anthropic",
                cost: 24.75
            ),
            NormalizedClientRow(
                client: "codex",
                canonicalModel: "  openai/GPT-5.4  ",
                rawModelId: "  openai/GPT-5.4  ",
                providerId: nil,
                tokens: codexTokens,
                subscriptionSource: "openai",
                cost: 5.90
            ),
            NormalizedClientRow(
                client: "opencode",
                canonicalModel: "z-ai/glm-5.3-flash",
                rawModelId: "z-ai/glm-5.3-flash",
                providerId: nil,
                tokens: codexTokens,
                subscriptionSource: nil,
                cost: 6.00
            )
        ]
        return NormalizedDay(
            date: "2026-12-23",
            totals: GraphJSON.Totals(tokens: rows.reduce(0) { $0 + $1.tokens.total }, messages: 15),
            rows: rows
        )
    }

    private static func makeBenchmarkDayRows() -> [GraphJSON.ClientRow] {
        benchmarkSpecs.enumerated().map { index, spec in
            let tokens = GraphJSON.TokenBreakdown(
                input: 100_000 + index * 10000,
                output: 50000 + index * 5000,
                cacheRead: 1_000_000 + index * 100_000,
                cacheWrite: 100_000 + index * 5000,
                reasoning: index.isMultiple(of: 3) ? 10000 : 0
            )
            return GraphJSON.ClientRow(
                client: spec.client,
                modelId: spec.model,
                tokens: tokens,
                cost: spec.cost
            )
        }
    }
}

final class SnapshotBuilderCacheOptimizationTests: XCTestCase {
    func testPreNormalizedHelpersMatchPublicPromptCacheMetricsAPIs() {
        let models = [
            "claude-sonnet-4", "claude-opus-4-6", "gpt-5.4", "codex-mini",
            "gpt-4.1", "o3-mini", "o4-mini", "gpt-4o", "o1",
            "gemini-2.5-pro", "gemini-3-pro", "gemini-2.0-flash", "gemini-1.5-pro",
            "glm-5", "deepseek-v4", ""
        ]
        for model in models {
            let normalized = ModelName.canonical(model)
            XCTAssertEqual(
                PromptCacheMetrics.pricingRatio(forNormalizedModel: normalized),
                PromptCacheMetrics.pricingRatio(forCanonicalModel: model),
                "Mismatch for model '\(model)'"
            )
        }

        let tokenCases = [
            SnapshotOptimizationFixtures.claudeTokens,
            SnapshotOptimizationFixtures.zeroCacheTokens,
            GraphJSON.TokenBreakdown(input: 100_000, output: 100_000, cacheRead: -50, cacheWrite: 50000, reasoning: 0),
            SnapshotOptimizationFixtures.writeHeavyTokens
        ]
        let costCases: [Double?] = [nil, 0, -5.0, Double.nan, Double.infinity, 12.5]

        for model in ["claude-sonnet-4", "gpt-5.4", "gemini-2.5-pro", "glm-5"] {
            let ratio = PromptCacheMetrics.pricingRatio(forNormalizedModel: ModelName.canonical(model))
            for tokens in tokenCases {
                for cost in costCases {
                    XCTAssertEqual(
                        PromptCacheMetrics.estimateSavings(pricingRatio: ratio, tokens: tokens, costUSD: cost),
                        PromptCacheMetrics.estimateSavings(canonicalModel: model, tokens: tokens, costUSD: cost)
                    )
                }
            }
        }
    }

    func testSnapshotBuilderAndPeriodSnapshotEquivalenceAcrossEdgeCases() throws {
        let contributions = SnapshotOptimizationFixtures.edgeCaseContributions()
        let totalTokens = contributions.reduce(0) { $0 + $1.totals.tokens }
        let snapshot = SnapshotBuilder.build(
            from: GraphJSON(summary: GraphJSON.Summary(totalTokens: totalTokens), contributions: contributions),
            now: SnapshotOptimizationFixtures.midday,
            calendar: SnapshotOptimizationFixtures.calendar
        )

        var expectedAllSavings = 0.0
        var expectedAllPricedCache = 0
        for contribution in contributions {
            for row in contribution.clients {
                if let est = PromptCacheMetrics.estimateSavings(
                    canonicalModel: row.modelId,
                    tokens: row.tokens,
                    costUSD: row.validCostUSD
                ) {
                    expectedAllSavings += est.savingsUSD
                    expectedAllPricedCache += est.pricedCacheTokens
                }
            }
        }
        XCTAssertEqual(snapshot.all.estimatedCacheSavingsUSD, expectedAllSavings, accuracy: 1e-9)
        XCTAssertEqual(snapshot.all.pricedCacheTokens, expectedAllPricedCache)

        for period in TimePeriod.allCases {
            let built = snapshot.period(period)
            let rebuilt = SnapshotBuilder.buildPeriodSnapshot(
                period: period,
                offset: 0,
                days: snapshot.dailyContributions,
                now: SnapshotOptimizationFixtures.midday,
                calendar: SnapshotOptimizationFixtures.calendar
            )
            XCTAssertEqual(built.bucket, rebuilt.bucket, "Bucket mismatch for period \(period)")
            XCTAssertEqual(built.modelTotals, rebuilt.modelTotals, "Model totals mismatch for period \(period)")
            XCTAssertEqual(built.agentTotals, rebuilt.agentTotals, "Agent totals mismatch for period \(period)")
            XCTAssertEqual(
                built.subscriptionUsage.keys.sorted(),
                rebuilt.subscriptionUsage.keys.sorted(),
                "Subscription keys mismatch for period \(period)"
            )
            for key in built.subscriptionUsage.keys {
                XCTAssertEqual(built.subscriptionUsage[key]?.bucket, rebuilt.subscriptionUsage[key]?.bucket)
                XCTAssertEqual(built.subscriptionUsage[key]?.agents, rebuilt.subscriptionUsage[key]?.agents)
            }
        }

        // Invalid calendar date keys must be excluded from both monthMessages and monthAgents.
        XCTAssertEqual(snapshot.months.map(\.key), ["2026-12"])
        let decMonth = try XCTUnwrap(snapshot.months.first)
        XCTAssertEqual(decMonth.messages, 37)
    }

    func testBuildPeriodSnapshotResolvesUnnormalizedNormalizedClientRowModels() throws {
        let day = SnapshotOptimizationFixtures.makeUnnormalizedDay()
        let period = SnapshotBuilder.buildPeriodSnapshot(
            period: .day,
            offset: 0,
            days: [day],
            now: SnapshotOptimizationFixtures.midday,
            calendar: SnapshotOptimizationFixtures.calendar
        )

        let expectedClaude = try XCTUnwrap(PromptCacheMetrics.estimateSavings(
            canonicalModel: "anthropic/claude-sonnet-4-20250514",
            tokens: SnapshotOptimizationFixtures.claudeTokens,
            costUSD: 24.75
        ))
        let expectedCodex = try XCTUnwrap(PromptCacheMetrics.estimateSavings(
            canonicalModel: "  openai/GPT-5.4  ",
            tokens: SnapshotOptimizationFixtures.codexTokens,
            costUSD: 5.90
        ))
        XCTAssertEqual(
            period.estimatedCacheSavingsUSD,
            expectedClaude.savingsUSD + expectedCodex.savingsUSD,
            accuracy: 1e-6
        )
        XCTAssertEqual(
            period.bucket.pricedCacheTokens,
            expectedClaude.pricedCacheTokens + expectedCodex.pricedCacheTokens
        )
        XCTAssertEqual(period.subscriptionUsage.count, 2)
    }

    func testSnapshotBuilder365DayBenchmark() {
        let graph = SnapshotOptimizationFixtures.make365DayFixture()

        let buildStart = Date()
        let snapshot = SnapshotBuilder.build(
            from: graph,
            now: SnapshotOptimizationFixtures.midday,
            calendar: SnapshotOptimizationFixtures.calendar
        )
        let buildElapsedMs = Date().timeIntervalSince(buildStart) * 1000

        let periodStart = Date()
        let yearSnapshot = SnapshotBuilder.buildPeriodSnapshot(
            period: .year,
            offset: 0,
            days: snapshot.dailyContributions,
            now: SnapshotOptimizationFixtures.midday,
            calendar: SnapshotOptimizationFixtures.calendar
        )
        let periodElapsedMs = Date().timeIntervalSince(periodStart) * 1000

        XCTAssertEqual(snapshot.dailyContributions.count, 365)
        XCTAssertEqual(snapshot.months.count, 13)
        XCTAssertGreaterThan(snapshot.all.estimatedCacheSavingsUSD, 0)
        XCTAssertEqual(snapshot.period(.year).bucket, yearSnapshot.bucket)
        XCTAssertGreaterThanOrEqual(buildElapsedMs, 0)
        XCTAssertGreaterThanOrEqual(periodElapsedMs, 0)
    }
}
