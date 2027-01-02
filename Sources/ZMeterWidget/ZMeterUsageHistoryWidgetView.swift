import Foundation
import SwiftUI
import WidgetKit
import ZMeterShared

struct ZMeterUsageHistoryWidgetEntryView: View {
    let entry: ZMeterWidgetEntry

    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            if let snapshot = entry.snapshot {
                ZMeterUsageHistoryWidgetView(
                    snapshot: snapshot,
                    now: entry.date,
                    isLarge: family == .systemLarge
                )
            } else {
                ZMeterEmptyWidgetView(isCompact: false)
            }
        }
        .statusColorPreferences(entry.snapshot?.displaySettings.statusColors ?? .default)
        .widgetURL(WidgetDeepLink.dashboardURL)
        .zmeterWidgetBackground()
    }
}

struct ZMeterUsageHistoryWidgetView: View {
    let snapshot: WidgetSnapshot
    let now: Date
    let isLarge: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.statusColorPreferences) private var statusColorPreferences
    @Environment(\.widgetRenderingMode) private var renderingMode

    private var visibleBars: [WidgetDailyUsageBar] {
        let allBars = snapshot.dailyUsageHistory ?? []
        let targetCount = isLarge ? 30 : 14
        return Array(allBars.suffix(targetCount))
    }

    private var averageTokens: Int {
        let active = visibleBars.filter { $0.totalTokens > 0 }
        guard !active.isEmpty else { return 0 }
        return SafeNumerics.sumSaturating(active.map(\.totalTokens)) / active.count
    }

    private var peakBar: WidgetDailyUsageBar? {
        visibleBars.max { $0.totalTokens < $1.totalTokens }
    }

    private var todayTokens: Int {
        snapshot.tokenTotals?.todayTokens ?? visibleBars.last?.totalTokens ?? 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: isLarge ? 12 : 8) {
            headerRow

            if visibleBars.isEmpty {
                emptyHistoryView
            } else {
                barChartCanvas
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                axisLabelsRow

                if isLarge {
                    largeSummaryRow
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var headerRow: some View {
        let isFullColor = renderingMode.isFullColor
        let highContrast = statusColorPreferences.effectiveHighContrast(for: colorSchemeContrast)
        let positiveColor = isFullColor
            ? SharedQuotaColors.positive(
                for: colorScheme,
                highContrast: highContrast,
                overrides: statusColorPreferences.overrides
            )
            : .primary
        let todayText = "\(SharedTokenFormatter.tokens(todayTokens)) \(L("today"))"
        let avgText = "\(widgetL("Avg", zh: "日均")) \(SharedTokenFormatter.tokens(averageTokens))/d"

        return HStack(alignment: .center, spacing: 6) {
            Text(widgetL("Usage History", zh: "用量趋势"))
                .font(.system(size: isLarge ? 15 : 14, weight: .semibold, design: .rounded))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)

            if snapshot.isStale(now: now) {
                ZMeterWidgetStaleBadge(
                    snapshot: snapshot,
                    now: now,
                    isFullColor: isFullColor,
                    colorScheme: colorScheme
                )
            }

            Spacer(minLength: 4)

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(todayText)
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(positiveColor)
                    .zmeterWidgetAccentable()
                Text(avgText)
                    .font(.system(size: 10.5, weight: .medium, design: .rounded).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.75)

            ZMeterWidgetRefreshButton()
        }
    }

    private var barChartCanvas: some View {
        let bars = visibleBars
        let maxTokens = max(1, bars.map(\.totalTokens).max() ?? 1)
        let isFullColor = renderingMode.isFullColor
        let isDark = colorScheme == .dark
        let gridOpacity: Double = isFullColor ? (isDark ? 0.08 : 0.07) : 0.16
        let highContrast = statusColorPreferences.effectiveHighContrast(for: colorSchemeContrast)
        let bottomColor: Color = isFullColor
            ? SharedQuotaColors.positive(
                for: colorScheme,
                highContrast: highContrast,
                overrides: statusColorPreferences.overrides
            )
            : .primary
        let topColor: Color = isFullColor
            ? Color(red: 0.08, green: 0.72, blue: 0.65)
            : .primary

        return Canvas { context, size in
            let gridLevels: [CGFloat] = [0.05, 0.50, 0.95]
            for level in gridLevels {
                let yPos = size.height * level
                var linePath = Path()
                linePath.move(to: CGPoint(x: 0, y: yPos))
                linePath.addLine(to: CGPoint(x: size.width, y: yPos))
                context.stroke(linePath, with: .color(Color.primary.opacity(gridOpacity)), lineWidth: 0.75)
            }

            guard !bars.isEmpty, size.width > 4, size.height > 8 else { return }
            let count = bars.count
            let gap: CGFloat = count > 20 ? 2.5 : 4.5
            let totalGaps = gap * CGFloat(max(0, count - 1))
            let barWidth = max(2, (size.width - totalGaps) / CGFloat(count))
            let topPadding: CGFloat = 4
            let usableHeight = max(4, size.height - topPadding)

            for (index, bar) in bars.enumerated() {
                let fraction = min(1.0, Double(bar.totalTokens) / Double(maxTokens))
                let barHeight = bar.totalTokens > 0
                    ? max(4, CGFloat(fraction) * usableHeight)
                    : 2
                let xPos = CGFloat(index) * (barWidth + gap)
                let yPos = size.height - barHeight
                let rect = CGRect(x: xPos, y: yPos, width: barWidth, height: barHeight)
                let corner = min(3.5, barWidth / 2)
                let roundedPath = Path(roundedRect: rect, cornerRadius: corner)
                let isLast = index == count - 1
                let opacity = if bar.totalTokens == 0 {
                    0.18
                } else if isLast {
                    1.0
                } else {
                    0.68 + 0.24 * fraction
                }
                let gradient = Gradient(colors: [topColor.opacity(opacity), bottomColor.opacity(opacity)])
                let shading = GraphicsContext.Shading.linearGradient(
                    gradient,
                    startPoint: CGPoint(x: rect.midX, y: rect.minY),
                    endPoint: CGPoint(x: rect.midX, y: rect.maxY)
                )
                context.fill(roundedPath, with: shading)
            }
        }
        .zmeterWidgetAccentable()
    }

    private var axisLabelsRow: some View {
        let isFullColor = renderingMode.isFullColor
        let highContrast = statusColorPreferences.effectiveHighContrast(for: colorSchemeContrast)
        let todayColor = isFullColor
            ? SharedQuotaColors.positive(
                for: colorScheme,
                highContrast: highContrast,
                overrides: statusColorPreferences.overrides
            )
            : .primary
        let labels = isLarge ? ["30d", "20d", "10d"] : ["14d", "10d", "5d"]

        return HStack {
            ForEach(labels, id: \.self) { label in
                Text(label)
                    .font(.system(size: 10, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            Text(L("Today"))
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .foregroundStyle(todayColor)
                .zmeterWidgetAccentable()
        }
    }

    private var largeSummaryRow: some View {
        let weekTokens = snapshot.tokenTotals?.weekTokens ?? 0
        let peakValue = peakBar.map { SharedTokenFormatter.tokens($0.totalTokens) } ?? "—"
        return HStack(spacing: 8) {
            summaryCard(title: L("Today"), value: SharedTokenFormatter.tokens(todayTokens))
            summaryCard(title: L("Week"), value: SharedTokenFormatter.tokens(weekTokens))
            summaryCard(title: widgetL("Peak Day", zh: "峰值日"), value: peakValue)
        }
    }

    private func summaryCard(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 13.5, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .zmeterWidgetCardChrome(cornerRadius: 10)
    }

    private var emptyHistoryView: some View {
        VStack(alignment: .leading, spacing: 4) {
            Spacer(minLength: 0)
            Text(widgetL("No usage history yet", zh: "暂无历史用量数据"))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(widgetL("Open ZMeter to scan local coding sessions.", zh: "打开 ZMeter 以扫描本地用量记录。"))
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
    }
}
