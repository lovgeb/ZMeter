import SwiftUI
import ZMeterCore

struct RecapCardView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let snapshot: UsageSnapshot
    @State private var selectedRange: RecapRange = .thisWeek

    var body: some View {
        let isChinese = prefersChinese
        let summary = RecapSummary.build(from: snapshot, range: selectedRange, chinese: isChinese)

        VStack(alignment: .leading, spacing: 10) {
            headerRow(isWeekly: selectedRange.isWeekly, chinese: isChinese)
            rangeSwitcher(chinese: isChinese)
            headlineSection(summary: summary, chinese: isChinese)
            highlightsGrid(summary: summary)
            if !summary.sparkline.isEmpty {
                sparklineSection(summary: summary)
            }
            exportButton(summary: summary)
        }
        .cardSurface(.standard)
    }

    private func headerRow(isWeekly: Bool, chinese: Bool) -> some View {
        let eyebrow = isWeekly
            ? (chinese ? "ZMeter · 周度回顾" : "ZMETER · WEEKLY RECAP")
            : (chinese ? "ZMeter · 月度回顾" : "ZMETER · MONTHLY RECAP")
        return HStack(spacing: 6) {
            Text(eyebrow)
                .font(ZType.section)
                .tracking(ZType.sectionTracking)
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Circle()
                .fill(ZColor.positiveSubtle(for: colorScheme))
                .frame(width: 6, height: 6)
        }
    }

    private func rangeSwitcher(chinese: Bool) -> some View {
        HStack(spacing: 3) {
            ForEach(RecapRange.allCases) { range in
                let isSelected = range == selectedRange
                Button {
                    withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                        selectedRange = range
                    }
                } label: {
                    Text(range.title(chinese: chinese))
                        .font(ZType.microMedium)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4.5)
                        .padding(.horizontal, 4)
                        .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                        .background(
                            isSelected
                                ? (colorScheme == .dark ? Color.white.opacity(0.14) : Color.white)
                                : Color.clear,
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(
            colorScheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.045),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
    }

    private func headlineSection(summary: RecapSummary, chinese: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(Fmt.tokens(summary.totalTokens))
                    .font(.system(size: 24, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.primary)
                Text(L("total tokens", chinese: chinese))
                    .font(ZType.caption)
                    .foregroundStyle(.secondary)
            }
            if let comparison = summary.comparison,
               let badgeText = comparison.formattedDeltaBadge(chinese: chinese)
            {
                let badgeForeground: Color = comparison.isNeutral
                    ? .secondary
                    : (comparison.isPositive
                        ? ZColor.positiveSubtle(for: colorScheme)
                        : ZColor.declineForeground(for: colorScheme))
                let badgeBackground: Color = comparison.isNeutral
                    ? ZColor.declineBackground(for: colorScheme)
                    : (comparison.isPositive
                        ? ZColor.positiveSubtle(for: colorScheme).opacity(0.14)
                        : ZColor.declineBackground(for: colorScheme))
                HStack(spacing: 4) {
                    Image(
                        systemName: comparison.isNeutral
                            ? "minus"
                            : (comparison.isPositive ? "arrow.up.right" : "arrow.down.right")
                    )
                    .font(.system(size: 9, weight: .semibold))
                    Text(badgeText)
                        .font(ZType.microSemibold.monospacedDigit())
                        .lineLimit(1)
                }
                .foregroundStyle(badgeForeground)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(badgeBackground, in: Capsule())
            }
        }
    }

    private func highlightsGrid(summary: RecapSummary) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 7), GridItem(.flexible(), spacing: 7)], spacing: 7) {
            highlightTile(label: L("Top Agent"), value: summary.topAgentText, accent: false)
            highlightTile(label: L("Top Model"), value: summary.topModelText, accent: false)
            highlightTile(label: L("Peak Day"), value: summary.peakDayText, accent: false)
            highlightTile(
                label: L("Cache Savings"),
                value: summary.cacheSavingsText,
                accent: summary.hasCacheSavings
            )
        }
    }

    private func highlightTile(label: String, value: String, accent: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return VStack(alignment: .leading, spacing: 2.5) {
            Text(label)
                .font(ZType.microMedium)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(ZType.rowTitleBold.monospacedDigit())
                .foregroundStyle(accent ? ZColor.positiveSubtle(for: colorScheme) : .primary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(
            colorScheme == .dark ? Color.white.opacity(0.05) : Color.black.opacity(0.03),
            in: shape
        )
        .overlay {
            shape.strokeBorder(
                colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.07),
                lineWidth: 0.6
            )
        }
    }

    private func sparklineSection(summary: RecapSummary) -> some View {
        let maxTokens = max(1, summary.sparkline.map(\.tokens).max() ?? 1)
        return VStack(alignment: .leading, spacing: 5) {
            CardHairline()
            HStack {
                Text(summary.range.isWeekly ? L("7-day pace (Mon–Sun)") : L("Daily pace"))
                    .font(ZType.micro)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                if let hint = summary.upcomingHint {
                    Text(hint)
                        .font(ZType.micro.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            HStack(alignment: .bottom, spacing: summary.range.isWeekly ? 6 : 2) {
                ForEach(summary.sparkline) { bar in
                    let ratio: CGFloat = bar.isUpcoming
                        ? 0.32
                        : (bar.tokens > 0 ? max(0.14, CGFloat(bar.tokens) / CGFloat(maxTokens)) : 0.08)
                    VStack(spacing: 3) {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(barFill(for: bar))
                            .frame(height: 30 * ratio)
                        if summary.range.isWeekly {
                            Text(bar.label)
                                .font(bar.isPeak ? ZType.microSemibold : ZType.micro)
                                .foregroundStyle(bar.isPeak ? Color.accentColor : Color.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .bottom)
                }
            }
            .frame(height: summary.range.isWeekly ? 46 : 32, alignment: .bottom)
        }
    }

    private func barFill(for bar: RecapSparklineBar) -> Color {
        if bar.isUpcoming {
            return colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.10)
        }
        if bar.isPeak {
            return Color.accentColor
        }
        return bar.tokens > 0
            ? Color.accentColor.opacity(0.68)
            : (colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.07))
    }
}

extension RecapCardView {
    private func exportButton(summary: RecapSummary) -> some View {
        Button {
            exportInteractiveHTML(summary: summary)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.down.doc")
                    .font(.system(size: 11, weight: .semibold))
                Text(L("Export Interactive HTML"))
                    .font(ZType.rowTitleBold)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .foregroundStyle(Color.white)
            .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(store.isExporting)
        .opacity(store.isExporting ? 0.6 : 1)
    }

    private func exportInteractiveHTML(summary: RecapSummary) {
        guard !store.isExporting else { return }
        let snap = snapshot
        let isChinese = prefersChinese
        let hourlyPoints = ReportHTMLHourlyPoint.fromHourlyEntries(Array(store.currentHourByClient.values))
        Task {
            let savedURL: URL?
            switch summary.exportTarget {
            case let .week(week, comparison):
                let opts = ReportHTMLOptions(
                    previousReportKey: comparison?.previousKey,
                    comparison: comparison,
                    dailyContributions: snap.dailyContributions,
                    hourlyPoints: hourlyPoints,
                    generatedAt: snap.generatedAt,
                    calendar: snap.calendar,
                    chinese: isChinese
                )
                savedURL = await ReportExporter.saveHTML(
                    week,
                    options: opts,
                    onExportStateChange: { store.setExporting($0) }
                )
            case let .month(month, comparison):
                let opts = ReportHTMLOptions(
                    previousReportKey: comparison?.previousKey,
                    comparison: comparison,
                    dailyContributions: snap.dailyContributions,
                    hourlyPoints: hourlyPoints,
                    generatedAt: snap.generatedAt,
                    calendar: snap.calendar,
                    chinese: isChinese
                )
                savedURL = await ReportExporter.saveHTML(
                    month,
                    options: opts,
                    onExportStateChange: { store.setExporting($0) }
                )
            }
            if let savedURL {
                store.notifyExported(url: savedURL)
            }
        }
    }
}
