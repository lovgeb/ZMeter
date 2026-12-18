import AppKit
import SwiftUI
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class AgentFilterBarTests: XCTestCase {
    private func makeSegments(_ ids: [String]) -> [ModelSegment] {
        ids.enumerated().map { idx, id in
            let tokens = max(1000, (ids.count - idx) * 100_000)
            return ModelSegment(
                model: id,
                tokens: tokens,
                input: tokens / 2,
                output: tokens / 4,
                cacheRead: tokens / 4,
                cacheWrite: 0,
                reasoning: 0
            )
        }
    }

    private func makePeriod(with segments: [ModelSegment]) -> PeriodSnapshot {
        let now = Date()
        let calendar = Calendar.current
        let dayFormatter = DateFormatter()
        dayFormatter.dateFormat = "yyyy-MM-dd"
        dayFormatter.calendar = calendar

        let rows = segments.map { seg in
            GraphJSON.ClientRow(
                client: seg.model,
                modelId: "model-\(seg.model)",
                tokens: GraphJSON.TokenBreakdown(
                    input: seg.input,
                    output: seg.output,
                    cacheRead: seg.cacheRead,
                    cacheWrite: seg.cacheWrite,
                    reasoning: seg.reasoning
                )
            )
        }
        let totalTokens = segments.reduce(0) { $0 + $1.tokens }
        let json = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: totalTokens),
            contributions: [
                GraphJSON.Contribution(
                    date: dayFormatter.string(from: now),
                    totals: GraphJSON.Totals(tokens: totalTokens, messages: 10),
                    clients: rows
                )
            ]
        )
        return SnapshotBuilder.build(from: json, now: now, calendar: calendar).period(.month)
    }

    func testPartitionFitsMoreAgentsAndPreservesHoverExpansionBudget() {
        let segments = makeSegments([
            "antigravity",
            "deveco",
            "antigravity-cli",
            "omp",
            "claude",
            "codex",
            "opencode",
            "zcode"
        ])
        let partition = AgentFilterLayout.partition(agentTotals: segments, activeAgent: nil)

        XCTAssertGreaterThanOrEqual(partition.visible.count, 5)
        XCTAssertEqual(partition.visible.count + partition.overflow.count, segments.count)

        let allWidth = AgentFilterLayout.allPillWidth(label: L("All"))
        let overflowWidth = partition.overflow.isEmpty
            ? 0
            : AgentFilterLayout.itemSpacing + AgentFilterLayout.overflowPillWidth(count: partition.overflow.count)
        let collapsedTotal = allWidth
            + CGFloat(partition.visible.count) * (AgentFilterLayout.itemSpacing + AgentFilterLayout.collapsedChipWidth)
            + overflowWidth

        for seg in partition.visible {
            let delta = AgentFilterLayout.expansionDelta(for: AgentStyle.displayName(for: seg.model))
            XCTAssertLessThanOrEqual(
                collapsedTotal + delta,
                AgentFilterLayout.defaultAvailableWidth,
                "Hovering \(seg.model) exceeds row budget"
            )
        }
    }

    func testPartitionFitsSixStandardAgentsWithoutOverflow() {
        let segments = makeSegments(["antigravity", "deveco", "omp", "claude", "codex", "zcode"])
        let partition = AgentFilterLayout.partition(agentTotals: segments, activeAgent: nil)

        XCTAssertEqual(partition.visible.map(\.model), segments.map(\.model))
        XCTAssertTrue(partition.overflow.isEmpty)
    }

    func testPartitionKeepsVisibleOrderAndPromotesOverflowSelection() {
        let segments = makeSegments([
            "antigravity",
            "deveco",
            "antigravity-cli",
            "omp",
            "claude",
            "codex",
            "opencode",
            "zcode"
        ])
        let baseline = AgentFilterLayout.partition(agentTotals: segments, activeAgent: nil)
        let visibleSelection = baseline.visible[baseline.visible.count - 1].model
        let kept = AgentFilterLayout.partition(agentTotals: segments, activeAgent: visibleSelection)
        XCTAssertEqual(kept.visible.map(\.model), baseline.visible.map(\.model))

        let overflowSelection = baseline.overflow[0].model
        let promoted = AgentFilterLayout.partition(agentTotals: segments, activeAgent: overflowSelection)
        XCTAssertEqual(promoted.visible.first?.model, overflowSelection)
        XCTAssertFalse(promoted.overflow.contains { $0.model == overflowSelection })
    }

    func testPartitionCapsLongCustomNameAndKeepsAtLeastOneVisible() {
        let segments = makeSegments([
            "very-long-custom-agent-identifier-exceeding-limit",
            "claude",
            "codex"
        ])
        let partition = AgentFilterLayout.partition(agentTotals: segments, activeAgent: nil)

        XCTAssertGreaterThanOrEqual(partition.visible.count, 1)
        let delta = AgentFilterLayout.expansionDelta(for: AgentStyle.displayName(for: segments[0].model))
        let maxExpectedDelta = AgentFilterLayout.iconLabelSpacing
            + AgentFilterLayout.maxExpandedLabelWidth
            + (AgentFilterLayout.expandedTrailingPadding - AgentFilterLayout.iconLeadingPadding)
        XCTAssertEqual(delta, maxExpectedDelta, accuracy: 0.5)
    }

    @MainActor
    func testAgentFilterChipRendersCircularAtRestAndExpandsOnHoverAcrossAppearances() {
        _ = NSApplication.shared
        for appearanceName in [NSAppearance.Name.aqua, NSAppearance.Name.darkAqua] {
            let collapsed = AgentFilterChip(
                clientID: "antigravity",
                displayName: "Antigravity",
                isSelected: false,
                isExpanded: false,
                tooltip: "Antigravity",
                onTap: {},
                onHoverChanged: { _ in }
            )
            let expanded = AgentFilterChip(
                clientID: "antigravity",
                displayName: "Antigravity",
                isSelected: true,
                isExpanded: true,
                tooltip: "Antigravity",
                onTap: {},
                onHoverChanged: { _ in }
            )

            let collapsedHost = NSHostingView(rootView: collapsed)
            collapsedHost.appearance = NSAppearance(named: appearanceName)
            collapsedHost.layoutSubtreeIfNeeded()
            let collapsedSize = collapsedHost.fittingSize

            let expandedHost = NSHostingView(rootView: expanded)
            expandedHost.appearance = NSAppearance(named: appearanceName)
            expandedHost.layoutSubtreeIfNeeded()
            let expandedSize = expandedHost.fittingSize

            XCTAssertLessThanOrEqual(collapsedSize.width, 26)
            XCTAssertEqual(collapsedSize.height, AgentFilterLayout.pillHeight, accuracy: 0.5)
            XCTAssertGreaterThan(expandedSize.width, collapsedSize.width + 20)
            XCTAssertEqual(expandedSize.height, collapsedSize.height, accuracy: 0.5)
        }
    }

    @MainActor
    func testAgentFilterBarStaysWithinPopoverCardBudgetWhenHovered() {
        _ = NSApplication.shared
        let segments = makeSegments([
            "antigravity",
            "deveco",
            "antigravity-cli",
            "omp",
            "claude",
            "codex",
            "opencode",
            "zcode"
        ])
        let period = makePeriod(with: segments)

        let unhoveredBar = AgentFilterBar(
            period: period,
            agentTotals: segments,
            activeAgent: nil,
            onSelectAgent: { _ in },
            initialHoveredAgentID: nil
        )
        let hoveredBar = AgentFilterBar(
            period: period,
            agentTotals: segments,
            activeAgent: nil,
            onSelectAgent: { _ in },
            initialHoveredAgentID: "antigravity-cli"
        )

        let unhoveredHost = NSHostingView(rootView: unhoveredBar)
        unhoveredHost.layoutSubtreeIfNeeded()
        let hoveredHost = NSHostingView(rootView: hoveredBar)
        hoveredHost.layoutSubtreeIfNeeded()

        XCTAssertLessThanOrEqual(unhoveredHost.fittingSize.width, AgentFilterLayout.defaultAvailableWidth)
        XCTAssertLessThanOrEqual(hoveredHost.fittingSize.width, AgentFilterLayout.defaultAvailableWidth)
    }
}
