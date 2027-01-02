import SwiftUI
import ZMeterCore

/// Reference-type callback container so `StackedBarsStaticLayer` carries no
/// closure fields that could interfere with SwiftUI `EquatableView` diffing.
final class StackedBarsCallbacks {
    var displayName: (String) -> String
    var dateLabel: ((String) -> String)?
    var onSelectDay: ((DayContribution) -> Void)?
    var onLayoutEvaluated: (() -> Void)?

    init(
        displayName: @escaping (String) -> String = { $0 },
        dateLabel: ((String) -> String)? = nil,
        onSelectDay: ((DayContribution) -> Void)? = nil,
        onLayoutEvaluated: (() -> Void)? = nil
    ) {
        self.displayName = displayName
        self.dateLabel = dateLabel
        self.onSelectDay = onSelectDay
        self.onLayoutEvaluated = onLayoutEvaluated
    }

    func update(
        displayName: @escaping (String) -> String,
        dateLabel: ((String) -> String)?,
        onSelectDay: ((DayContribution) -> Void)?
    ) {
        self.displayName = displayName
        self.dateLabel = dateLabel
        self.onSelectDay = onSelectDay
    }
}

/// Non-publishing width box populated by a background `GeometryReader` so
/// `StackedBars` can map pointer X coordinates without wrapping
/// `StackedBarsStaticLayer` in an outer `GeometryReader` closure.
final class StackedBarsWidthBox {
    var width: CGFloat = 0
}

/// Equatable static bar layer for `StackedBars` so pointer hover transitions
/// across day bars skip recomputing `maxTotal`, `StackedBars.layoutSegments`,
/// slice views, accessibility labels, and localized tooltips.
struct StackedBarsStaticLayer: View, Equatable {
    let days: [DayContribution]
    let height: CGFloat?
    let usesThemeColors: Bool
    let modelColors: [String: Color]?
    let highlightedSeries: String?
    let colorScheme: ColorScheme
    let prefersChinese: Bool
    let hasSelectAction: Bool
    let callbacks: StackedBarsCallbacks

    static func == (lhs: StackedBarsStaticLayer, rhs: StackedBarsStaticLayer) -> Bool {
        lhs.days == rhs.days
            && lhs.height == rhs.height
            && lhs.usesThemeColors == rhs.usesThemeColors
            && lhs.modelColors == rhs.modelColors
            && lhs.highlightedSeries == rhs.highlightedSeries
            && lhs.colorScheme == rhs.colorScheme
            && lhs.prefersChinese == rhs.prefersChinese
            && lhs.hasSelectAction == rhs.hasSelectAction
    }

    var body: some View {
        if let height {
            barsRow(height: height)
        } else {
            GeometryReader { geo in
                barsRow(height: geo.size.height)
            }
        }
    }

    private func barsRow(height: CGFloat) -> some View {
        let maxTotal = computeMaxTotal()
        return HStack(alignment: .bottom, spacing: 2) {
            ForEach(days) { day in
                barColumn(for: day, maxTotal: maxTotal, height: height)
            }
        }
        .frame(maxHeight: .infinity, alignment: .bottom)
    }

    private func computeMaxTotal() -> Int {
        callbacks.onLayoutEvaluated?()
        return max(days.map(\.totalTokens).max() ?? 0, 1)
    }

    private func barColumn(for day: DayContribution, maxTotal: Int, height: CGFloat) -> some View {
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
            callbacks.onSelectDay?(day)
        }
        .transaction { $0.animation = nil }
        .accessibilityElement()
        .accessibilityAddTraits(hasSelectAction ? .isButton : [])
        .accessibilityLabel(
            "\(callbacks.dateLabel?(day.date) ?? day.date), "
                + "\(Fmt.tokens(day.totalTokens)) \(L("tok", chinese: prefersChinese))"
        )
        .help(StackedBars.tooltip(day, displayName: callbacks.displayName, dateLabel: callbacks.dateLabel))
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
        Color.clear
            .overlay(alignment: .bottom) {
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
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
