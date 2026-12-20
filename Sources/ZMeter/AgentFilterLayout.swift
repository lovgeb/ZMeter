import AppKit
import ZMeterCore

enum AgentFilterLayout {
    static let pillHeight: CGFloat = 22
    static let iconSize: CGFloat = 14
    static let iconLeadingPadding: CGFloat = 4
    static let expandedTrailingPadding: CGFloat = 8
    static let iconLabelSpacing: CGFloat = 4
    static let itemSpacing: CGFloat = 5
    static let maxExpandedLabelWidth: CGFloat = 112
    static let collapsedChipWidth: CGFloat = iconSize + iconLeadingPadding * 2
    static let floatingPreviewHeight: CGFloat = 20
    static let floatingPreviewGap: CGFloat = 4
    static let floatingPreviewHorizontalPadding: CGFloat = 8
    static let defaultAvailableWidth: CGFloat =
        ZMetrics.popoverWidth - ZMetrics.contentPadding * 2 - ZMetrics.cardPadding * 2

    struct Partition: Equatable {
        let visible: [ModelSegment]
        let overflow: [ModelSegment]
    }

    static func measureTextWidth(_ text: String, weight: NSFont.Weight = .semibold) -> CGFloat {
        let font = NSFont.systemFont(ofSize: 10, weight: weight)
        return NSAttributedString(string: text, attributes: [.font: font]).size().width
    }

    static func expansionDelta(
        for displayName: String,
        measureWidth: (String) -> CGFloat = { measureTextWidth($0) }
    ) -> CGFloat {
        let labelWidth = min(ceil(measureWidth(displayName)) + 2, maxExpandedLabelWidth)
        return iconLabelSpacing + labelWidth + (expandedTrailingPadding - iconLeadingPadding)
    }

    static func chipWidth(
        for displayName: String,
        isSelected: Bool,
        measureWidth: (String) -> CGFloat = { measureTextWidth($0) }
    ) -> CGFloat {
        isSelected
            ? collapsedChipWidth + expansionDelta(for: displayName, measureWidth: measureWidth)
            : collapsedChipWidth
    }

    static func allPillWidth(
        label: String,
        measureWidth: (String) -> CGFloat = { measureTextWidth($0) }
    ) -> CGFloat {
        ceil(measureWidth(label)) + 18
    }

    static func overflowPillWidth(
        count: Int,
        measureWidth: (String) -> CGFloat = { measureTextWidth($0) }
    ) -> CGFloat {
        ceil(measureWidth("+\(count)")) + 30
    }

    static func restingRowWidth(
        partition: Partition,
        activeAgent: String?,
        allLabel: String = L("All"),
        measureWidth: (String) -> CGFloat = { measureTextWidth($0) }
    ) -> CGFloat {
        var total = allPillWidth(label: allLabel, measureWidth: measureWidth)
        for seg in partition.visible {
            let width = chipWidth(
                for: AgentStyle.displayName(for: seg.model),
                isSelected: activeAgent == seg.model,
                measureWidth: measureWidth
            )
            total += itemSpacing + width
        }
        if !partition.overflow.isEmpty {
            total += itemSpacing + overflowPillWidth(count: partition.overflow.count, measureWidth: measureWidth)
        }
        return total
    }

    static func chipFrames(
        partition: Partition,
        activeAgent: String?,
        allLabel: String = L("All"),
        measureWidth: (String) -> CGFloat = { measureTextWidth($0) }
    ) -> [String: CGRect] {
        var cursorX = allPillWidth(label: allLabel, measureWidth: measureWidth)
        var frames: [String: CGRect] = [:]
        for seg in partition.visible {
            cursorX += itemSpacing
            let width = chipWidth(
                for: AgentStyle.displayName(for: seg.model),
                isSelected: activeAgent == seg.model,
                measureWidth: measureWidth
            )
            frames[seg.model] = CGRect(x: cursorX, y: 0, width: width, height: pillHeight)
            cursorX += width
        }
        return frames
    }

    static func clampedPreviewOriginX(
        anchorCenterX: CGFloat,
        pillWidth: CGFloat,
        containerWidth: CGFloat
    ) -> CGFloat {
        let clampedWidth = min(pillWidth, containerWidth)
        let idealX = anchorCenterX - clampedWidth / 2
        return min(max(0, idealX), max(0, containerWidth - clampedWidth))
    }

    static func previewAgentID(
        hoveredAgentID: String?,
        focusedAgentID: String?,
        activeAgent: String?,
        visible: [ModelSegment]
    ) -> String? {
        let candidates = [hoveredAgentID, focusedAgentID].compactMap { $0 }
        for candidate in candidates where candidate != activeAgent {
            if visible.contains(where: { $0.model == candidate }) {
                return candidate
            }
        }
        return nil
    }

    static func overflowAccessibilityLabel(count: Int, chinese: Bool = prefersChinese) -> String {
        if chinese {
            return "更多 \(count) 个 Agent"
        }
        return count == 1 ? "1 more agent" : "\(count) more agents"
    }

    static func partition(
        agentTotals: [ModelSegment],
        activeAgent: String?,
        allLabel: String = L("All"),
        availableWidth: CGFloat = defaultAvailableWidth,
        measureWidth: (String) -> CGFloat = { measureTextWidth($0) }
    ) -> Partition {
        let initialCount = fitCount(
            for: agentTotals,
            allLabel: allLabel,
            availableWidth: availableWidth,
            measureWidth: measureWidth
        )
        let promotedIndex = activeAgent.flatMap { active in
            agentTotals.firstIndex(where: { $0.model == active })
        }
        let ordered: [ModelSegment]
        let finalCount: Int
        if let idx = promotedIndex, idx >= initialCount {
            var reordered = agentTotals
            let chosen = reordered.remove(at: idx)
            reordered.insert(chosen, at: 0)
            ordered = reordered
            finalCount = fitCount(
                for: reordered,
                allLabel: allLabel,
                availableWidth: availableWidth,
                measureWidth: measureWidth
            )
        } else {
            ordered = agentTotals
            finalCount = initialCount
        }
        return Partition(
            visible: Array(ordered.prefix(finalCount)),
            overflow: Array(ordered.dropFirst(finalCount))
        )
    }

    private static func fitCount(
        for ordered: [ModelSegment],
        allLabel: String,
        availableWidth: CGFloat,
        measureWidth: (String) -> CGFloat
    ) -> Int {
        guard !ordered.isEmpty else { return 0 }
        let allWidth = allPillWidth(label: allLabel, measureWidth: measureWidth)
        for count in stride(from: ordered.count, through: 1, by: -1) {
            let visibleSlice = ordered.prefix(count)
            let overflowCount = ordered.count - count
            let overflowSlot = overflowCount > 0
                ? (itemSpacing + overflowPillWidth(count: overflowCount, measureWidth: measureWidth))
                : 0
            let collapsedTotal = allWidth + CGFloat(count) * (itemSpacing + collapsedChipWidth) + overflowSlot
            // Reserve static width for one expanded active chip within availableWidth.
            let activeChipReserve = visibleSlice.map {
                expansionDelta(for: AgentStyle.displayName(for: $0.model), measureWidth: measureWidth)
            }.max() ?? 0
            if collapsedTotal + activeChipReserve <= availableWidth {
                return count
            }
        }
        return 1
    }
}
