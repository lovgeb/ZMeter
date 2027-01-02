import SwiftUI
import ZMeterCore

/// Equatable static bar layer for `StackedBars` so pointer hover transitions
/// across day bars skip recomputing `maxTotal`, `StackedBars.layoutSegments`,
/// slice views, accessibility labels, and localized tooltips.
struct StackedBarsStaticLayer: View, Equatable {
    let days: [DayContribution]
    let height: CGFloat
    let usesThemeColors: Bool
    let modelColors: [String: Color]?
    let highlightedSeries: String?
    let colorScheme: ColorScheme
    let prefersChinese: Bool
    let displayName: (String) -> String
    let dateLabel: ((String) -> String)?
    let onSelectDay: ((DayContribution) -> Void)?
    var onLayoutEvaluated: (() -> Void)?

    static func == (lhs: StackedBarsStaticLayer, rhs: StackedBarsStaticLayer) -> Bool {
        lhs.days == rhs.days
            && lhs.height == rhs.height
            && lhs.usesThemeColors == rhs.usesThemeColors
            && lhs.modelColors == rhs.modelColors
            && lhs.highlightedSeries == rhs.highlightedSeries
            && lhs.colorScheme == rhs.colorScheme
            && lhs.prefersChinese == rhs.prefersChinese
            && (lhs.onSelectDay == nil) == (rhs.onSelectDay == nil)
    }

    var body: some View {
        let maxTotal = computeMaxTotal()
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(days) { day in
                barColumn(for: day, maxTotal: maxTotal)
            }
        }
        .frame(maxHeight: .infinity, alignment: .bottom)
    }

    private func computeMaxTotal() -> Int {
        onLayoutEvaluated?()
        return max(days.map(\.totalTokens).max() ?? 0, 1)
    }

    private func barColumn(for day: DayContribution, maxTotal: Int) -> some View {
        let barHeight = day.totalTokens > 0
            ? min(height, max(2, CGFloat(day.totalTokens) / CGFloat(maxTotal) * height))
            : 0
        let slices = StackedBars.layoutSegments(day.segments, totalBarHeight: barHeight)

        return VStack(spacing: 1) {
            // slices are ordered largest/primary-first; reversed puts
            // the biggest slice at the bottom and any tail cap at top
            ForEach(slices.reversed()) { slice in
                let sliceOpacity: Double = {
                    guard let highlightedSeries else { return 1.0 }
                    return (!slice.isTail && slice.model == highlightedSeries) ? 1.0 : 0.22
                }()
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(sliceColor(slice))
                    .overlay {
                        RoundedRectangle(cornerRadius: 1.5)
                            .strokeBorder(sliceBorder(slice), lineWidth: 0.5)
                    }
                    .frame(height: slice.height)
                    .opacity(sliceOpacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .contentShape(Rectangle())
        .onTapGesture {
            onSelectDay?(day)
        }
        .transaction { $0.animation = nil }
        .accessibilityElement()
        .accessibilityAddTraits(onSelectDay != nil ? .isButton : [])
        .accessibilityLabel(
            "\(dateLabel?(day.date) ?? day.date), \(Fmt.tokens(day.totalTokens)) \(L("tok", chinese: prefersChinese))"
        )
        .help(StackedBars.tooltip(day, displayName: displayName, dateLabel: dateLabel))
    }

    private func sliceColor(_ slice: StackedBars.RenderedSlice) -> Color {
        if slice.isTail {
            return Color.secondary.opacity(colorScheme == .dark ? 0.36 : 0.28)
        }
        if let modelColors {
            return modelColors[slice.model] ?? ModelColor.color(for: slice.model)
        }
        return AgentStyle.color(for: slice.model)
    }

    private func sliceBorder(_ slice: StackedBars.RenderedSlice) -> Color {
        guard usesThemeColors, !slice.isTail else { return .clear }
        return AgentStyle.swatchBorder(for: slice.model, colorScheme: colorScheme)
    }
}

/// Separate hover border layer aligned to the exact 2-point spacing and
/// equal-width slot layout of `StackedBarsStaticLayer`.
struct StackedBarsHoverOverlay: View {
    let days: [DayContribution]
    let hoveredDayDate: String?
    let colorScheme: ColorScheme

    var body: some View {
        if let hoveredDayDate, days.contains(where: { $0.date == hoveredDayDate }) {
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(days) { day in
                    Group {
                        if day.date == hoveredDayDate {
                            RoundedRectangle(cornerRadius: 3)
                                .strokeBorder(
                                    Color.primary.opacity(colorScheme == .dark ? 0.85 : 0.70),
                                    lineWidth: 1.25
                                )
                        } else {
                            Color.clear
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transaction { $0.animation = nil }
                }
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}
