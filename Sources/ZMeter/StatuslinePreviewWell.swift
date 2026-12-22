import SwiftUI
import ZMeterCore

/// Recessed dark monospace terminal preview well reflecting the user's live statusline config.
struct StatuslinePreviewWell: View {
    let config: StatuslineConfig
    let quota: ProviderQuota?
    let todayBucket: Bucket?
    let now: Date

    private struct PreviewSpan: Identifiable {
        let id: Int
        let text: String
        let color: Color
    }

    private var monochrome: Color { Color(red: 0.89, green: 0.89, blue: 0.90) }
    private var mutedDot: Color { Color(red: 0.54, green: 0.57, blue: 0.63) }
    private var greenTint: Color { Color(red: 0.28, green: 0.89, blue: 0.40) }
    private var amberTint: Color { Color(red: 1.0, green: 0.72, blue: 0.41) }
    private var redTint: Color { Color(red: 1.0, green: 0.45, blue: 0.42) }
    private var cyanTint: Color { Color(red: 0.42, green: 0.82, blue: 0.96) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(buildSpans()) { span in
                    Text(span.text)
                        .font(.system(size: 11, weight: .regular, design: .monospaced).monospacedDigit())
                        .foregroundStyle(span.color)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(red: 0.055, green: 0.055, blue: 0.065), in: shape)
        .overlay { shape.strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5) }
    }

    private func buildSpans() -> [PreviewSpan] {
        var spans: [PreviewSpan] = []
        appendQuotaSpans(to: &spans)
        appendSummarySpans(to: &spans)
        if spans.isEmpty {
            spans.append(PreviewSpan(id: 0, text: "ZMeter", color: monochrome))
        }
        return spans
    }

    private func appendQuotaSpans(to spans: inout [PreviewSpan]) {
        let hasQuota = config.show5h || config.show7d || config.showProgressBar
            || config.showPace || config.showResetCountdown
        guard hasQuota else { return }

        let providerName = quota?.provider ?? "Claude"
        let sessionPct = quota?.sessionRemainingPercent ?? 78.0
        let weeklyPct = quota?.weeklyRemainingPercent ?? 64.0
        let resetDate = quota?.sessionResetsAt ?? quota?.weeklyResetsAt ?? now.addingTimeInterval(2 * 3600 + 14 * 60)
        let tier = quota.flatMap { CLIFormatter.statuslinePaceTier(for: $0, now: now) } ?? .roomToSpare
        let quotaTint = quotaColor(remainingPercent: sessionPct, tier: tier)

        var metricCount = 0
        func add(_ text: String, color: Color) {
            spans.append(PreviewSpan(id: spans.count, text: text, color: color))
        }
        func addDotIfNeeded() {
            if metricCount > 0 { add("·", color: mutedDot) }
            metricCount += 1
        }

        add(providerName, color: monochrome)
        if config.show5h {
            addDotIfNeeded()
            add("5h \(Int(sessionPct.rounded()))%", color: quotaTint)
        }
        if config.show7d {
            addDotIfNeeded()
            add("7d \(Int(weeklyPct.rounded()))%", color: quotaTint)
        }
        if config.showProgressBar {
            add(CLIFormatter.progressBar(remainingPercent: sessionPct), color: quotaTint)
            metricCount += 1
        }
        if config.showPace {
            addDotIfNeeded()
            add(tier.label, color: config.ansiMode == .off ? monochrome : paceColor(for: tier))
        }
        if config.showResetCountdown, let countdown = Fmt.resetCountdown(until: resetDate, now: now) {
            addDotIfNeeded()
            add(countdown, color: Color(red: 0.75, green: 0.78, blue: 0.84))
        }
    }

    private func appendSummarySpans(to spans: inout [PreviewSpan]) {
        if config.showTokens {
            if !spans.isEmpty { spans.append(PreviewSpan(id: spans.count, text: "·", color: mutedDot)) }
            let tokens = todayBucket?.tokens ?? 124_000
            let tokenTint = config.ansiMode == .basic ? cyanTint : monochrome
            spans.append(PreviewSpan(id: spans.count, text: "Today \(Fmt.tokens(tokens)) tok", color: tokenTint))
        }
        if config.showCost {
            if !spans.isEmpty { spans.append(PreviewSpan(id: spans.count, text: "·", color: mutedDot)) }
            let cost = todayBucket?.estimatedCostUSD ?? 4.20
            let costTint = config.ansiMode == .off ? monochrome : amberTint
            spans.append(PreviewSpan(id: spans.count, text: Fmt.usd(cost), color: costTint))
        }
    }

    private func quotaColor(remainingPercent: Double, tier: StatuslinePaceTier) -> Color {
        switch config.ansiMode {
        case .off:
            monochrome
        case .basic:
            if remainingPercent <= 15 { redTint } else if remainingPercent <= 35 { amberTint } else { greenTint }
        case .pace:
            paceColor(for: tier)
        }
    }

    private func paceColor(for tier: StatuslinePaceTier) -> Color {
        switch tier {
        case .runningHot: redTint
        case .onTrack: amberTint
        case .roomToSpare: greenTint
        }
    }
}

/// Compact wrapping flow layout for segment toggle pills inside the 368pt popover.
struct StatuslineFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 5
    var verticalSpacing: CGFloat = 5

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var rowWidth: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalHeight: CGFloat = 0
        var widestRow: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            let needed = rowWidth == 0 ? size.width : rowWidth + horizontalSpacing + size.width
            if needed > maxWidth, rowWidth > 0 {
                widestRow = max(widestRow, rowWidth)
                totalHeight += rowHeight + verticalSpacing
                rowWidth = size.width
                rowHeight = size.height
            } else {
                rowWidth = needed
                rowHeight = max(rowHeight, size.height)
            }
        }
        widestRow = max(widestRow, rowWidth)
        totalHeight += rowHeight
        return CGSize(width: widestRow, height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        var cursorX = bounds.minX
        var cursorY = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if cursorX > bounds.minX, cursorX + size.width > bounds.maxX {
                cursorX = bounds.minX
                cursorY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: cursorX, y: cursorY), proposal: ProposedViewSize(size))
            cursorX += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
