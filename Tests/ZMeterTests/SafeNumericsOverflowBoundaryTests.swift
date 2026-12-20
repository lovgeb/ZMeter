import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore
import ZMeterShared

final class SafeNumericsOverflowBoundaryTests: XCTestCase {
    private func makeAntigravityEntry(tokens: Int, messages: Int) -> HourlyJSON.Entry {
        HourlyJSON.Entry(
            hour: "10",
            clients: [AntigravityReader.clientID],
            models: ["gemini-4-pro"],
            input: tokens,
            output: 0,
            cacheRead: 0,
            cacheWrite: 0,
            messageCount: messages
        )
    }

    private func makeUniformUsage(_ value: Int) -> DayModelUsage {
        DayModelUsage(
            messages: value,
            input: value,
            output: value,
            cacheRead: value,
            cacheWrite: value,
            reasoning: value
        )
    }

    func testLiveDataLoaderBuildLiveAgentsSaturatesAndHandlesNegativeInputs() {
        let now = Date()
        let emptyGraph = GraphJSON(summary: GraphJSON.Summary(totalTokens: 0), contributions: [])
        let snapshot = SnapshotBuilder.build(from: emptyGraph, now: now)

        let overflowSummary = AntigravitySummary(
            daily: [:],
            lastActivity: now,
            lastWrite: now,
            currentHour: ReaderHourStats(tokens: Int.max, messages: Int.max),
            liveModels: []
        )
        let overflowAgents = LiveDataLoader.buildLiveAgents(
            snapshot: snapshot,
            hourlyEntries: [makeAntigravityEntry(tokens: 1, messages: 1)],
            autoclaw: nil,
            omp: nil,
            deveco: nil,
            antigravity: overflowSummary,
            t3: nil,
            openchamber: nil,
            now: now
        )
        let overflowAgent = overflowAgents.first { $0.id == AntigravityReader.clientID }
        XCTAssertEqual(overflowAgent?.hour?.tokens, Int.max)
        XCTAssertEqual(overflowAgent?.hour?.messages, Int.max)

        let negativeSummary = AntigravitySummary(
            daily: [:],
            lastActivity: now,
            lastWrite: now,
            currentHour: ReaderHourStats(tokens: Int.min, messages: -10),
            liveModels: []
        )
        let negativeAgents = LiveDataLoader.buildLiveAgents(
            snapshot: snapshot,
            hourlyEntries: [makeAntigravityEntry(tokens: 50, messages: -5)],
            autoclaw: nil,
            omp: nil,
            deveco: nil,
            antigravity: negativeSummary,
            t3: nil,
            openchamber: nil,
            now: now
        )
        let negativeAgent = negativeAgents.first { $0.id == AntigravityReader.clientID }
        XCTAssertEqual(negativeAgent?.hour?.tokens, 50)
        XCTAssertEqual(negativeAgent?.hour?.messages, 0)
    }

    @MainActor
    func testStoreRecomputeWorkingSaturatesAndHandlesNegativeInputs() {
        let now = Date()
        let store = Store()
        store.currentHourByClient = [
            AntigravityReader.clientID: makeAntigravityEntry(tokens: 1, messages: 1)
        ]
        store.antigravity = AntigravitySummary(
            daily: [:],
            lastActivity: now,
            lastWrite: now,
            currentHour: ReaderHourStats(tokens: Int.max, messages: Int.max),
            liveModels: []
        )

        store.recomputeWorking()
        let overflowAgent = store.liveAgents.first { $0.id == AntigravityReader.clientID }
        XCTAssertEqual(overflowAgent?.hour?.tokens, Int.max)
        XCTAssertEqual(overflowAgent?.hour?.messages, Int.max)

        store.currentHourByClient = [
            AntigravityReader.clientID: makeAntigravityEntry(tokens: 25, messages: -4)
        ]
        store.antigravity = AntigravitySummary(
            daily: [:],
            lastActivity: now,
            lastWrite: now,
            currentHour: ReaderHourStats(tokens: Int.min, messages: -8),
            liveModels: []
        )

        store.recomputeWorking()
        let negativeAgent = store.liveAgents.first { $0.id == AntigravityReader.clientID }
        XCTAssertEqual(negativeAgent?.hour?.tokens, 25)
        XCTAssertEqual(negativeAgent?.hour?.messages, 0)
    }

    func testDayModelUsageSubtractClampsOverflowAndUnderflow() {
        var maxUsage = makeUniformUsage(Int.max)
        maxUsage.subtract(makeUniformUsage(-1))
        XCTAssertEqual(maxUsage.messages, Int.max)
        XCTAssertEqual(maxUsage.input, Int.max)
        XCTAssertEqual(maxUsage.output, Int.max)
        XCTAssertEqual(maxUsage.cacheRead, Int.max)
        XCTAssertEqual(maxUsage.cacheWrite, Int.max)
        XCTAssertEqual(maxUsage.reasoning, Int.max)

        var minUsage = makeUniformUsage(Int.min)
        minUsage.subtract(makeUniformUsage(1))
        XCTAssertEqual(minUsage.messages, 0)
        XCTAssertEqual(minUsage.input, 0)
        XCTAssertEqual(minUsage.output, 0)
        XCTAssertEqual(minUsage.cacheRead, 0)
        XCTAssertEqual(minUsage.cacheWrite, 0)
        XCTAssertEqual(minUsage.reasoning, 0)

        var normalUsage = DayModelUsage(
            messages: 5,
            input: 100,
            output: 40,
            cacheRead: 30,
            cacheWrite: 20,
            reasoning: 10
        )
        normalUsage.subtract(DayModelUsage(
            messages: 2,
            input: 60,
            output: 50,
            cacheRead: 10,
            cacheWrite: 20,
            reasoning: 5
        ))
        XCTAssertEqual(normalUsage.messages, 3)
        XCTAssertEqual(normalUsage.input, 40)
        XCTAssertEqual(normalUsage.output, 0)
        XCTAssertEqual(normalUsage.cacheRead, 20)
        XCTAssertEqual(normalUsage.cacheWrite, 0)
        XCTAssertEqual(normalUsage.reasoning, 5)
    }

    func testQuotaDefaultContextAndWidgetSnapshotSaturateAliasedProviders() {
        let usage: [String: Int] = [
            "openai": Int.max,
            "codex": 1,
            "claude": Int.min,
            "cursor": -50,
            "zcode": 100,
            "z.ai": 250
        ]

        let context = QuotaDefaultContext(providerTokenUsage: usage)
        XCTAssertEqual(context.providerTokenUsage["codex"], Int.max)
        XCTAssertNil(context.providerTokenUsage["claude"])
        XCTAssertNil(context.providerTokenUsage["cursor"])
        XCTAssertEqual(context.providerTokenUsage["z.ai"], 350)

        let snapshot = WidgetSnapshot(
            generatedAt: Date(timeIntervalSince1970: 1_760_000_000),
            tokenTotals: nil,
            quotas: [],
            displaySettings: .default,
            providerTokenUsage: usage
        )
        XCTAssertEqual(snapshot.providerTokenUsage["codex"], Int.max)
        XCTAssertNil(snapshot.providerTokenUsage["claude"])
        XCTAssertNil(snapshot.providerTokenUsage["cursor"])
        XCTAssertEqual(snapshot.providerTokenUsage["z.ai"], 350)
        XCTAssertEqual(snapshot.quotaDefaultContext.providerTokenUsage["codex"], Int.max)
    }
}

final class SafeNumericsViewOverflowBoundaryTests: XCTestCase {
    private func localDayString(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = Calendar.current.timeZone
        return formatter.string(from: date)
    }

    private func makeModelSegment(_ name: String, tokens: Int) -> ModelSegment {
        ModelSegment(
            model: name,
            tokens: tokens,
            input: 0,
            output: 0,
            cacheRead: 0,
            cacheWrite: 0,
            reasoning: 0
        )
    }

    func testDeduplicatedAttributedTokensSaturatesAcrossProviders() {
        let now = Date()
        let todayKey = localDayString(for: now)
        let graph = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: Int.max),
            contributions: [
                GraphJSON.Contribution(
                    date: todayKey,
                    totals: GraphJSON.Totals(tokens: Int.max, messages: 2),
                    clients: [
                        GraphJSON.ClientRow(
                            client: "claude",
                            modelId: "claude-opus-4",
                            tokens: GraphJSON.TokenBreakdown(
                                input: Int.max,
                                output: 0,
                                cacheRead: 0,
                                cacheWrite: 0,
                                reasoning: 0
                            )
                        ),
                        GraphJSON.ClientRow(
                            client: "codex",
                            modelId: "gpt-5.4",
                            tokens: GraphJSON.TokenBreakdown(
                                input: Int.max,
                                output: 0,
                                cacheRead: 0,
                                cacheWrite: 0,
                                reasoning: 0
                            )
                        )
                    ]
                )
            ]
        )
        let snapshot = SnapshotBuilder.build(from: graph, now: now)
        let day = snapshot.period(.day)

        let total = SubscriptionSectionView.deduplicatedAttributedTokens(
            for: ["claude", "openai", "codex"],
            in: day
        )
        XCTAssertEqual(total, Int.max)
    }

    func testStackedBarsLayoutSegmentsSaturatesExtremeAndFiltersNegativeSegments() {
        let segments = [
            makeModelSegment("m-1", tokens: Int.max),
            makeModelSegment("m-2", tokens: Int.max),
            makeModelSegment("m-3", tokens: Int.max),
            makeModelSegment("m-neg", tokens: -100),
            makeModelSegment("m-min", tokens: Int.min)
        ]

        let collapsed = StackedBars.layoutSegments(
            segments,
            totalBarHeight: 4,
            minSliceHeight: 1.5,
            gap: 1.0,
            maxNamedSlices: 1
        )
        XCTAssertEqual(collapsed.count, 1)
        XCTAssertEqual(collapsed[0].tokens, Int.max)

        let withTail = StackedBars.layoutSegments(
            segments,
            totalBarHeight: 40,
            minSliceHeight: 1.5,
            gap: 1.0,
            maxNamedSlices: 1
        )
        XCTAssertEqual(withTail.count, 2)
        XCTAssertEqual(withTail.first(where: \.isTail)?.tokens, Int.max)

        let onlyNegative = StackedBars.layoutSegments(
            [makeModelSegment("neg", tokens: -1), makeModelSegment("min", tokens: Int.min)],
            totalBarHeight: 40
        )
        XCTAssertTrue(onlyNegative.isEmpty)
    }
}
