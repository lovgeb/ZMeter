import AppKit
import SwiftUI
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class AgentFilterBarTests: XCTestCase {
    static func makeSegments(_ ids: [String]) -> [ModelSegment] {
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

    static func makePeriod(with segments: [ModelSegment]) -> PeriodSnapshot {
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

    private func makeSegments(_ ids: [String]) -> [ModelSegment] {
        Self.makeSegments(ids)
    }

    private func makePeriod(with segments: [ModelSegment]) -> PeriodSnapshot {
        Self.makePeriod(with: segments)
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
        let part: (String?) -> AgentFilterLayout.Partition = {
            AgentFilterLayout.partition(agentTotals: segments, activeAgent: $0, availableWidth: 316)
        }
        let baseline = part(nil)
        let kept = part(baseline.visible[baseline.visible.count - 1].model)
        XCTAssertEqual(kept.visible.map(\.model), baseline.visible.map(\.model))

        XCTAssertFalse(baseline.overflow.isEmpty)
        let overflowSelection = baseline.overflow[0].model
        let promoted = part(overflowSelection)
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
    private func hostedSize(for view: some View, appearance: NSAppearance.Name? = nil) -> CGSize {
        let host = NSHostingView(rootView: view)
        if let appearance {
            host.appearance = NSAppearance(named: appearance)
        }
        host.layoutSubtreeIfNeeded()
        return host.fittingSize
    }

    @MainActor
    func testAgentFilterChipRendersCircularAtRestAndExpandsWhenSelectedAcrossAppearances() {
        _ = NSApplication.shared
        for appearanceName in [NSAppearance.Name.aqua, NSAppearance.Name.darkAqua] {
            let collapsedSize = hostedSize(
                for: AgentFilterChip(
                    clientID: "antigravity",
                    displayName: "Antigravity",
                    isSelected: false,
                    tooltip: "Antigravity",
                    onTap: {},
                    onHoverChanged: { _ in }
                ),
                appearance: appearanceName
            )
            let focusedSize = hostedSize(
                for: AgentFilterChip(
                    clientID: "antigravity",
                    displayName: "Antigravity",
                    isSelected: false,
                    isFocused: true,
                    tooltip: "Antigravity",
                    onTap: {},
                    onHoverChanged: { _ in }
                ),
                appearance: appearanceName
            )
            let expandedSize = hostedSize(
                for: AgentFilterChip(
                    clientID: "antigravity",
                    displayName: "Antigravity",
                    isSelected: true,
                    tooltip: "Antigravity",
                    onTap: {},
                    onHoverChanged: { _ in }
                ),
                appearance: appearanceName
            )

            XCTAssertLessThanOrEqual(collapsedSize.width, 26)
            XCTAssertEqual(collapsedSize.height, AgentFilterLayout.pillHeight, accuracy: 0.5)
            XCTAssertEqual(focusedSize.width, collapsedSize.width, accuracy: 0.5)
            XCTAssertEqual(focusedSize.height, collapsedSize.height, accuracy: 0.5)
            XCTAssertGreaterThan(expandedSize.width, collapsedSize.width + 20)
            XCTAssertEqual(expandedSize.height, collapsedSize.height, accuracy: 0.5)
        }
    }

    @MainActor
    func testAgentFilterBarStaysWithinPopoverCardBudgetWhenHovered() {
        _ = NSApplication.shared
        let segments = makeSegments([
            "antigravity", "deveco", "antigravity-cli", "omp", "claude", "codex", "opencode", "zcode"
        ])
        let period = makePeriod(with: segments)

        let unhoveredSize = hostedSize(for: AgentFilterBar(
            period: period, agentTotals: segments, activeAgent: nil, onSelectAgent: { _ in }
        ))
        let hoveredSize = hostedSize(for: AgentFilterBar(
            period: period,
            agentTotals: segments,
            activeAgent: nil,
            onSelectAgent: { _ in },
            initialHoveredAgentID: "antigravity-cli"
        ))

        XCTAssertLessThanOrEqual(unhoveredSize.width, AgentFilterLayout.defaultAvailableWidth)
        XCTAssertLessThanOrEqual(hoveredSize.width, AgentFilterLayout.defaultAvailableWidth)
        XCTAssertEqual(unhoveredSize.width, hoveredSize.width, accuracy: 0.5)
    }

    @MainActor
    func testActiveChipPinnedAtRestAndZeroSiblingShiftOnHoverAndFocusAcrossAppearances() {
        _ = NSApplication.shared
        let segments = makeSegments([
            "antigravity", "deveco", "antigravity-cli", "omp", "claude", "codex", "opencode", "zcode"
        ])
        let period = makePeriod(with: segments)

        for appearance in [NSAppearance.Name.aqua, NSAppearance.Name.darkAqua] {
            let allWidth = hostedSize(
                for: AgentFilterBar(period: period, agentTotals: segments, activeAgent: nil, onSelectAgent: { _ in }),
                appearance: appearance
            ).width
            let activeWidth = hostedSize(
                for: AgentFilterBar(
                    period: period, agentTotals: segments, activeAgent: "antigravity-cli", onSelectAgent: { _ in }
                ),
                appearance: appearance
            ).width
            let hoverWidth = hostedSize(
                for: AgentFilterBar(
                    period: period,
                    agentTotals: segments,
                    activeAgent: "antigravity-cli",
                    onSelectAgent: { _ in },
                    initialHoveredAgentID: "claude"
                ),
                appearance: appearance
            ).width
            let focusWidth = hostedSize(
                for: AgentFilterBar(
                    period: period,
                    agentTotals: segments,
                    activeAgent: "antigravity-cli",
                    onSelectAgent: { _ in },
                    initialFocusedAgentID: "claude"
                ),
                appearance: appearance
            ).width

            XCTAssertGreaterThan(activeWidth, allWidth + 20)
            XCTAssertLessThanOrEqual(activeWidth, AgentFilterLayout.defaultAvailableWidth)
            XCTAssertEqual(hoverWidth, activeWidth, accuracy: 0.5)
            XCTAssertEqual(focusWidth, activeWidth, accuracy: 0.5)
        }
    }
}

final class AgentFilterPreviewTests: XCTestCase {
    @MainActor
    func testOverflowPromotionKeepsExpandedLabelWithinBudgetAcrossAppearances() {
        _ = NSApplication.shared
        let segments = AgentFilterBarTests.makeSegments([
            "antigravity", "deveco", "antigravity-cli", "omp", "claude", "codex",
            "opencode", "zcode", "cursor", "trae", "gemini"
        ])
        let period = AgentFilterBarTests.makePeriod(with: segments)
        let baseline = AgentFilterLayout.partition(agentTotals: segments, activeAgent: nil)
        guard let promotedID = baseline.overflow.first?.model else {
            XCTFail("Expected at least one overflow agent")
            return
        }

        let promoted = AgentFilterLayout.partition(agentTotals: segments, activeAgent: promotedID)
        XCTAssertEqual(promoted.visible.first?.model, promotedID)
        XCTAssertFalse(promoted.overflow.contains { $0.model == promotedID })

        let allWidth = AgentFilterLayout.allPillWidth(label: L("All"))
        let overflowWidth = promoted.overflow.isEmpty
            ? 0
            : AgentFilterLayout.itemSpacing + AgentFilterLayout.overflowPillWidth(count: promoted.overflow.count)
        let collapsedTotal = allWidth
            + CGFloat(promoted.visible.count) * (AgentFilterLayout.itemSpacing + AgentFilterLayout.collapsedChipWidth)
            + overflowWidth
        let promotedDelta = AgentFilterLayout.expansionDelta(for: AgentStyle.displayName(for: promotedID))
        XCTAssertLessThanOrEqual(collapsedTotal + promotedDelta, AgentFilterLayout.defaultAvailableWidth)

        for appearance in [NSAppearance.Name.aqua, NSAppearance.Name.darkAqua] {
            let host = NSHostingView(rootView: AgentFilterBar(
                period: period, agentTotals: segments, activeAgent: promotedID, onSelectAgent: { _ in }
            ))
            host.appearance = NSAppearance(named: appearance)
            host.layoutSubtreeIfNeeded()
            XCTAssertLessThanOrEqual(host.fittingSize.width, AgentFilterLayout.defaultAvailableWidth)
        }
    }

    func testFloatingPreviewOffsetClampsWithinContainerWidth() {
        let width = AgentFilterLayout.defaultAvailableWidth
        let pill: CGFloat = 120

        XCTAssertEqual(
            AgentFilterLayout.floatingPreviewOffsetX(anchorMidX: 20, pillWidth: pill, containerWidth: width),
            0,
            accuracy: 0.5
        )
        XCTAssertEqual(
            AgentFilterLayout.floatingPreviewOffsetX(anchorMidX: 160, pillWidth: pill, containerWidth: width),
            100,
            accuracy: 0.5
        )
        XCTAssertEqual(
            AgentFilterLayout.floatingPreviewOffsetX(anchorMidX: width - 16, pillWidth: pill, containerWidth: width),
            width - pill,
            accuracy: 0.5
        )
        XCTAssertEqual(
            AgentFilterLayout.floatingPreviewOffsetX(anchorMidX: 160, pillWidth: width + 80, containerWidth: width),
            0,
            accuracy: 0.5
        )
    }

    func testFocusStateTransitionsResolveFloatingPreviewCorrectly() {
        let visible = ["antigravity-cli", "deveco", "claude", "codex"]
        let resolve: (String?, String?) -> String? = { hover, focus in
            AgentFilterPreview.resolvedAgentID(
                hoveredAgentID: hover,
                focusedAgentID: focus,
                activeAgent: "antigravity-cli",
                visibleAgentIDs: visible
            )
        }

        XCTAssertEqual(resolve(nil, "claude"), "claude")
        XCTAssertEqual(resolve(nil, "codex"), "codex")
        XCTAssertNil(resolve(nil, "antigravity-cli"))
        XCTAssertNil(resolve(nil, "opencode"))
        XCTAssertEqual(resolve("deveco", "claude"), "deveco")
        XCTAssertNil(resolve(nil, nil))
    }

    func testOverflowAccessibilityLabelLocalizesCount() {
        XCTAssertEqual(AgentFilterBar.overflowAccessibilityLabel(count: 1, chinese: false), "1 more agent")
        XCTAssertEqual(AgentFilterBar.overflowAccessibilityLabel(count: 3, chinese: false), "3 more agents")
        XCTAssertEqual(AgentFilterBar.overflowAccessibilityLabel(count: 2, chinese: true), "更多 2 个 Agent")
    }
}
