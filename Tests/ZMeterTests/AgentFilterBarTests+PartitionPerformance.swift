import XCTest
@testable import ZMeter
@testable import ZMeterCore

extension AgentFilterBarTests {
    private static let twentyAgentIDs = [
        "antigravity",
        "deveco",
        "antigravity-cli",
        "omp",
        "claude",
        "codex",
        "opencode",
        "zcode",
        "cursor",
        "windsurf",
        "cline",
        "roo",
        "aider",
        "amp",
        "gemini",
        "copilot",
        "augment",
        "continue",
        "goose",
        "kilo"
    ]

    private static func deterministicWidth(_ text: String) -> CGFloat {
        CGFloat(text.count) * 6.5
    }

    private static func referenceFitCount(
        for ordered: [ModelSegment],
        activeAgent: String?,
        allLabel: String,
        availableWidth: CGFloat,
        measureWidth: (String) -> CGFloat
    ) -> Int {
        guard !ordered.isEmpty else { return 0 }
        let allWidth = AgentFilterLayout.allPillWidth(label: allLabel, measureWidth: measureWidth)
        let activeReserve = activeAgent.map {
            AgentFilterLayout.expansionDelta(for: AgentStyle.displayName(for: $0), measureWidth: measureWidth)
        } ?? 0
        for count in stride(from: ordered.count, through: 1, by: -1) {
            let visibleSlice = ordered.prefix(count)
            let overflowCount = ordered.count - count
            let overflowSlot = overflowCount > 0
                ? AgentFilterLayout.itemSpacing
                + AgentFilterLayout.overflowPillWidth(count: overflowCount, measureWidth: measureWidth)
                : 0
            let collapsedTotal = allWidth
                + CGFloat(count) * (AgentFilterLayout.itemSpacing + AgentFilterLayout.collapsedChipWidth)
                + overflowSlot
            let maxVisibleDelta = visibleSlice.map {
                AgentFilterLayout.expansionDelta(
                    for: AgentStyle.displayName(for: $0.model),
                    measureWidth: measureWidth
                )
            }.max() ?? 0
            let reserve = visibleSlice.contains { $0.model == activeAgent }
                ? max(maxVisibleDelta, activeReserve)
                : maxVisibleDelta
            if collapsedTotal + reserve <= availableWidth {
                return count
            }
        }
        return 1
    }

    /// Reference implementation mirroring the original quadratic scan to assert identical outputs.
    private static func referencePartition(
        agentTotals: [ModelSegment],
        activeAgent: String?,
        allLabel: String,
        availableWidth: CGFloat,
        measureWidth: (String) -> CGFloat
    ) -> AgentFilterLayout.Partition {
        let initialCount = referenceFitCount(
            for: agentTotals,
            activeAgent: activeAgent,
            allLabel: allLabel,
            availableWidth: availableWidth,
            measureWidth: measureWidth
        )
        let activeIndex = activeAgent.flatMap { active in
            agentTotals.firstIndex { $0.model == active }
        }
        let ordered: [ModelSegment]
        let finalCount: Int
        if let idx = activeIndex, idx >= initialCount {
            var reordered = agentTotals
            let chosen = reordered.remove(at: idx)
            reordered.insert(chosen, at: 0)
            ordered = reordered
            finalCount = referenceFitCount(
                for: reordered,
                activeAgent: activeAgent,
                allLabel: allLabel,
                availableWidth: availableWidth,
                measureWidth: measureWidth
            )
        } else {
            ordered = agentTotals
            finalCount = initialCount
        }
        return AgentFilterLayout.Partition(
            visible: Array(ordered.prefix(finalCount)),
            overflow: Array(ordered.dropFirst(finalCount))
        )
    }

    func testPartitionUsesLinearMeasurementsAndMatchesReferenceForTwelveAndTwentyAgents() {
        for agentCount in [12, 20] {
            let segments = Self.makeSegments(Array(Self.twentyAgentIDs.prefix(agentCount)))
            let activeCandidates: [String?] = [nil, segments[0].model, segments[agentCount - 1].model]
            for activeAgent in activeCandidates {
                var measurementCount = 0
                let actual = AgentFilterLayout.partition(
                    agentTotals: segments,
                    activeAgent: activeAgent,
                    allLabel: "All",
                    availableWidth: AgentFilterLayout.defaultAvailableWidth,
                    measureWidth: { text in
                        measurementCount += 1
                        return Self.deterministicWidth(text)
                    }
                )
                var referenceMeasurementCount = 0
                let expected = Self.referencePartition(
                    agentTotals: segments,
                    activeAgent: activeAgent,
                    allLabel: "All",
                    availableWidth: AgentFilterLayout.defaultAvailableWidth,
                    measureWidth: { text in
                        referenceMeasurementCount += 1
                        return Self.deterministicWidth(text)
                    }
                )

                XCTAssertEqual(actual, expected, "Mismatch for \(agentCount) agents, active=\(activeAgent ?? "nil")")
                XCTAssertLessThanOrEqual(
                    measurementCount,
                    agentCount * 2,
                    "Expected linear measurement count for \(agentCount) agents (got \(measurementCount))"
                )
                XCTAssertLessThan(
                    measurementCount,
                    referenceMeasurementCount,
                    "Expected fewer measurements than quadratic baseline for \(agentCount) agents"
                )
            }
        }
    }

    func testPartitionHandlesEmptySingleAgentAndLocaleChanges() {
        var emptyMeasures = 0
        let empty = AgentFilterLayout.partition(
            agentTotals: [],
            activeAgent: nil,
            allLabel: "All",
            measureWidth: { text in
                emptyMeasures += 1
                return Self.deterministicWidth(text)
            }
        )
        XCTAssertTrue(empty.visible.isEmpty)
        XCTAssertTrue(empty.overflow.isEmpty)
        XCTAssertEqual(emptyMeasures, 0)

        var singleMeasures = 0
        let singleSegments = Self.makeSegments(["claude"])
        let single = AgentFilterLayout.partition(
            agentTotals: singleSegments,
            activeAgent: "claude",
            allLabel: "All",
            measureWidth: { text in
                singleMeasures += 1
                return Self.deterministicWidth(text)
            }
        )
        XCTAssertEqual(single.visible, singleSegments)
        XCTAssertTrue(single.overflow.isEmpty)
        XCTAssertEqual(singleMeasures, 2)

        AgentFilterPartitionCache.shared.clear()
        let segments = Self.makeSegments(Array(Self.twentyAgentIDs.prefix(12)))
        _ = AgentFilterLayout.partition(agentTotals: segments, activeAgent: nil, allLabel: "All")
        XCTAssertEqual(AgentFilterPartitionCache.shared.missCount, 1)
        _ = AgentFilterLayout.partition(agentTotals: segments, activeAgent: nil, allLabel: "全部")
        XCTAssertEqual(AgentFilterPartitionCache.shared.missCount, 2)
        XCTAssertEqual(AgentFilterPartitionCache.shared.count, 2)
    }

    func testPartitionCacheSlicesFreshTokenCountsAndBypassesCustomMeasureClosure() {
        AgentFilterPartitionCache.shared.clear()
        let ids = Array(Self.twentyAgentIDs.prefix(12))
        let initialSegments = Self.makeSegments(ids)
        let activeOverflow = ids[ids.count - 1]

        let first = AgentFilterLayout.partition(
            agentTotals: initialSegments,
            activeAgent: activeOverflow,
            allLabel: "All"
        )
        XCTAssertEqual(AgentFilterPartitionCache.shared.missCount, 1)
        XCTAssertEqual(AgentFilterPartitionCache.shared.hitCount, 0)

        let updatedSegments = initialSegments.map { seg in
            ModelSegment(
                model: seg.model,
                tokens: seg.tokens + 50000,
                input: seg.input + 25000,
                output: seg.output + 25000,
                cacheRead: seg.cacheRead,
                cacheWrite: seg.cacheWrite,
                reasoning: seg.reasoning
            )
        }
        let cached = AgentFilterLayout.partition(
            agentTotals: updatedSegments,
            activeAgent: activeOverflow,
            allLabel: "All"
        )
        XCTAssertEqual(AgentFilterPartitionCache.shared.hitCount, 1)
        XCTAssertEqual(cached.visible.map(\.model), first.visible.map(\.model))
        XCTAssertEqual(cached.overflow.map(\.model), first.overflow.map(\.model))
        XCTAssertEqual(cached.visible.first?.tokens, (first.visible.first?.tokens ?? 0) + 50000)

        var customCalls = 0
        _ = AgentFilterLayout.partition(
            agentTotals: updatedSegments,
            activeAgent: activeOverflow,
            allLabel: "All",
            measureWidth: { text in
                customCalls += 1
                return Self.deterministicWidth(text)
            }
        )
        XCTAssertGreaterThan(customCalls, 0)
        XCTAssertEqual(AgentFilterPartitionCache.shared.hitCount, 1)
        XCTAssertEqual(AgentFilterPartitionCache.shared.missCount, 1)
    }

    func testPartitionCacheIsBoundedAndIgnoresNonFiniteWidths() {
        let cache = AgentFilterPartitionCache(maxEntries: 3)
        let decision = AgentFilterPartitionDecision(promotedIndex: nil, visibleCount: 2)
        for idx in 0 ..< 5 {
            let key = AgentFilterPartitionCacheKey(
                agentIDs: ["claude-\(idx)"],
                activeAgent: nil,
                allLabel: "All",
                availableWidth: 316
            )
            cache.store(decision, for: key)
        }
        XCTAssertEqual(cache.count, 3)
        XCTAssertNil(cache.decision(for: AgentFilterPartitionCacheKey(
            agentIDs: ["claude-0"],
            activeAgent: nil,
            allLabel: "All",
            availableWidth: 316
        )))
        XCTAssertNotNil(cache.decision(for: AgentFilterPartitionCacheKey(
            agentIDs: ["claude-4"],
            activeAgent: nil,
            allLabel: "All",
            availableWidth: 316
        )))

        AgentFilterPartitionCache.shared.clear()
        let segments = Self.makeSegments(["claude", "codex"])
        _ = AgentFilterLayout.partition(agentTotals: segments, activeAgent: nil, availableWidth: .nan)
        XCTAssertEqual(AgentFilterPartitionCache.shared.count, 0)
    }
}
