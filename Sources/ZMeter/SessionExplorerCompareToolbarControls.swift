import SwiftUI
import ZMeterCore

/// Shared visual palette and formatting helpers for Session Explorer Compare mode.
enum ComparePalette {
    static let rangeA = Color(red: 0.365, green: 0.557, blue: 0.945)
    static let rangeB = Color(red: 0.933, green: 0.596, blue: 0.0)

    static func deltaForeground(delta: Double, colorScheme: ColorScheme) -> Color {
        if delta < -1e-9 {
            return ZColor.positive(for: colorScheme)
        }
        if delta > 1e-9 {
            return ZColor.warning(for: colorScheme)
        }
        return .secondary
    }

    static func badgeBackground(
        delta: Double,
        percent: ComparisonDeltaPercent,
        colorScheme: ColorScheme
    ) -> Color {
        if case .percent = percent {
            if delta < -1e-9 {
                return ZColor.positive(for: colorScheme).opacity(colorScheme == .dark ? 0.16 : 0.12)
            }
            if delta > 1e-9 {
                return ZColor.warning(for: colorScheme).opacity(colorScheme == .dark ? 0.16 : 0.12)
            }
        }
        return colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.06)
    }

    static func badgeForeground(
        delta: Double,
        percent: ComparisonDeltaPercent,
        colorScheme: ColorScheme
    ) -> Color {
        if case .percent = percent {
            return deltaForeground(delta: delta, colorScheme: colorScheme)
        }
        return .secondary
    }

    static func formatRange(_ range: ComparisonDateRange) -> String {
        let includeYear = range.startKey.prefix(4) != range.endKey.prefix(4)
        let start = Fmt.shortDay(range.startKey, includeYear: includeYear)
        let end = Fmt.shortDay(range.endKey, includeYear: includeYear)
        return start == end ? start : "\(start) – \(end)"
    }

    static func formatSignedTokens(_ delta: Int) -> String {
        if delta == 0 {
            return "0"
        }
        return delta > 0 ? "+\(Fmt.tokens(delta))" : Fmt.tokens(delta)
    }

    static func formatCost(_ usd: Double, context: CurrencyDisplayContext) -> String {
        Fmt.currency(usd, currency: context.currency, exchangeRates: context.exchangeRates)
    }

    static func formatSignedCost(_ usdDelta: Double, context: CurrencyDisplayContext) -> String {
        Fmt.currencySigned(usdDelta, currency: context.currency, exchangeRates: context.exchangeRates)
    }
}

/// Segmented mode switcher (`Sessions | Compare | Optimize`) anchored on the leading edge of the toolbar.
struct SessionExplorerModeSwitcher: View {
    @Binding var mode: SessionExplorerMode
    let paneBorder: Color

    var body: some View {
        SessionExplorerSegmentedControl(
            selection: $mode,
            options: [
                .init(title: L("Sessions"), value: .sessions),
                .init(title: L("Compare"), value: .compare),
                .init(title: L("Optimize"), value: .optimize)
            ],
            paneBorder: paneBorder
        )
    }
}

/// Compare-mode toolbar controls: preset selector, Range A / B date pickers with Swap, and Cost / Tokens toggle.
struct SessionExplorerCompareToolbarControls: View {
    @ObservedObject var state: SessionExplorerWindowState
    let referenceDate: Date
    let calendar: Calendar
    let paneBorder: Color

    @State private var showingRangeAPopover = false
    @State private var showingRangeBPopover = false

    var body: some View {
        HStack(spacing: 8) {
            presetMenu
            Spacer(minLength: 4)
            rangeControlGroup
            Spacer(minLength: 4)
            metricToggle
        }
    }

    private var presetMenu: some View {
        SessionExplorerToolbarMenu(
            title: state.comparePreset.label,
            leadingSystemImage: "calendar",
            paneBorder: paneBorder
        ) {
            ForEach(ComparisonPreset.allCases) { preset in
                if preset == .custom {
                    Divider()
                }
                Button {
                    state.applyComparePreset(preset, referenceDate: referenceDate, calendar: calendar)
                } label: {
                    if state.comparePreset == preset {
                        Label(preset.label, systemImage: "checkmark")
                    } else {
                        Text(preset.label)
                    }
                }
            }
        }
    }

    private var rangeControlGroup: some View {
        HStack(spacing: 6) {
            rangePillButton(
                title: L("Range A"),
                range: state.compareRangeA,
                dotColor: ComparePalette.rangeA,
                isPresented: $showingRangeAPopover
            ) { start, end in
                state.updateCompareRangeA(start: start, end: end, calendar: calendar)
            }

            Button {
                state.swapCompareRanges()
            } label: {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 24)
                    .sessionExplorerToolbarPillChrome(paneBorder: paneBorder)
            }
            .buttonStyle(.plain)
            .help(L("Swap Range A and Range B"))
            .accessibilityLabel(L("Swap Range A and Range B"))

            rangePillButton(
                title: L("Range B"),
                range: state.compareRangeB,
                dotColor: ComparePalette.rangeB,
                isPresented: $showingRangeBPopover
            ) { start, end in
                state.updateCompareRangeB(start: start, end: end, calendar: calendar)
            }
        }
    }

    private func rangePillButton(
        title: String,
        range: ComparisonDateRange,
        dotColor: Color,
        isPresented: Binding<Bool>,
        onChange: @escaping (Date, Date) -> Void
    ) -> some View {
        Button {
            isPresented.wrappedValue.toggle()
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 7, height: 7)
                Text(ComparePalette.formatRange(range))
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .padding(.horizontal, SessionExplorerToolbarMetrics.pillHorizontalPadding)
            .padding(.vertical, SessionExplorerToolbarMetrics.pillVerticalPadding)
            .sessionExplorerToolbarPillChrome(paneBorder: paneBorder)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityDescriptor(
            AccessibilityDescriptors.compareRangePicker(
                rangeLabel: title,
                formattedRange: ComparePalette.formatRange(range)
            )
        )
        .accessibilityAddTraits(.isButton)
        .popover(isPresented: isPresented, arrowEdge: .bottom) {
            CompareRangePickerPopover(
                title: title,
                dotColor: dotColor,
                range: range,
                referenceDate: referenceDate,
                calendar: calendar,
                onChange: onChange
            )
        }
    }

    private var metricToggle: some View {
        SessionExplorerSegmentedControl(
            selection: $state.compareMetric,
            options: [
                .init(title: L("Cost"), value: .cost),
                .init(title: L("Tokens"), value: .tokens)
            ],
            paneBorder: paneBorder
        )
    }
}

private struct CompareRangePickerPopover: View {
    let title: String
    let dotColor: Color
    let range: ComparisonDateRange
    let referenceDate: Date
    let calendar: Calendar
    let onChange: (Date, Date) -> Void

    @State private var startDate: Date
    @State private var endDate: Date

    init(
        title: String,
        dotColor: Color,
        range: ComparisonDateRange,
        referenceDate: Date,
        calendar: Calendar,
        onChange: @escaping (Date, Date) -> Void
    ) {
        self.title = title
        self.dotColor = dotColor
        self.range = range
        self.referenceDate = referenceDate
        self.calendar = calendar
        self.onChange = onChange
        _startDate = State(initialValue: range.startDate(calendar: calendar) ?? referenceDate)
        _endDate = State(initialValue: range.endDate(calendar: calendar) ?? referenceDate)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 8, height: 8)
                Text(title)
                    .font(ZType.rowTitleBold)
                    .foregroundStyle(.primary)
            }
            DatePicker(L("Start"), selection: $startDate, displayedComponents: .date)
                .datePickerStyle(.field)
                .font(ZType.rowTitle)
            DatePicker(L("End"), selection: $endDate, displayedComponents: .date)
                .datePickerStyle(.field)
                .font(ZType.rowTitle)
        }
        .padding(14)
        .frame(width: 220)
        .onChange(of: startDate) { nextStart in
            onChange(nextStart, endDate)
        }
        .onChange(of: endDate) { nextEnd in
            onChange(startDate, nextEnd)
        }
    }
}
