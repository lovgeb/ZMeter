import SwiftUI

/// Wraps compact banner action pills onto subsequent rows when they exceed
/// the available width (for example alongside "Refreshing…" or longer localizations).
struct BannerPillFlowLayout: Layout {
    private struct Arrangement {
        let size: CGSize
        let frames: [CGRect]
    }

    var horizontalSpacing: CGFloat = 6
    var verticalSpacing: CGFloat = 6

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache _: inout ()
    ) -> CGSize {
        arrange(subviews: subviews, maxWidth: proposal.width ?? .infinity).size
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal _: ProposedViewSize,
        subviews: Subviews,
        cache _: inout ()
    ) {
        let arrangement = arrange(subviews: subviews, maxWidth: bounds.width)
        for (index, frame) in arrangement.frames.enumerated() where index < subviews.count {
            subviews[index].place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: frame.width, height: frame.height)
            )
        }
    }

    private func arrange(subviews: Subviews, maxWidth: CGFloat) -> Arrangement {
        let limit = maxWidth.isFinite && maxWidth > 0 ? maxWidth : .infinity
        var frames: [CGRect] = []
        frames.reserveCapacity(subviews.count)

        var rowIndices: [Int] = []
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var maxRowWidth: CGFloat = 0

        func alignCurrentRow() {
            for idx in rowIndices {
                let frame = frames[idx]
                let centeredY = currentY + (rowHeight - frame.height) / 2
                frames[idx].origin.y = centeredY
            }
            rowIndices.removeAll(keepingCapacity: true)
        }

        for subview in subviews {
            let ideal = subview.sizeThatFits(.unspecified)
            let clampedWidth = min(ideal.width, limit)
            let itemSize = clampedWidth < ideal.width
                ? subview.sizeThatFits(ProposedViewSize(width: clampedWidth, height: nil))
                : ideal

            if currentX > 0, currentX + horizontalSpacing + itemSize.width > limit {
                alignCurrentRow()
                currentX = 0
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }

            let originX = currentX > 0 ? currentX + horizontalSpacing : 0
            let index = frames.count
            frames.append(CGRect(origin: CGPoint(x: originX, y: currentY), size: itemSize))
            rowIndices.append(index)
            currentX = originX + itemSize.width
            rowHeight = max(rowHeight, itemSize.height)
            maxRowWidth = max(maxRowWidth, currentX)
        }

        alignCurrentRow()
        let totalHeight = frames.isEmpty ? 0 : currentY + rowHeight
        return Arrangement(size: CGSize(width: maxRowWidth, height: totalHeight), frames: frames)
    }
}
