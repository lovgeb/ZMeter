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

/// Segmented mode switcher (`Sessions | Compare`) anchored on the leading edge of the toolbar.
struct SessionExplorerModeSwitcher: View {
    @Binding var mode: SessionExplorerMode
    let paneBorder: Color
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 2) {
            modePill(title: L("Sessions"), target: .sessions)
            modePill(title: L("Compare"), target: .compare)
        }
        .padding(2)
        .background(
            colorScheme == .dark ? Color.black.opacity(0.32) : Color.black.opacity(0.05),
            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(paneBorder, lineWidth: 0.6)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func modePill(title: String, target: SessionExplorerMode) -> some View {
        let isSelected = mode == target
        return Button {
            mode = target
        } label: {
            Text(title)
                .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? .primary : .secondary)
                .lineLimit(1)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    isSelected
                        ? (colorScheme == .dark ? Color.white.opacity(0.14) : Color.white)
                        : Color.clear,
                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
    }
}

/// Compare-mode toolbar controls: preset selector, Range A / B date pickers with Swap, and Cost / Tokens toggle.
struct SessionExplorerCompareToolbarControls: View {
    @ObservedObject var state: SessionExplorerWindowState
    let referenceDate: Date
    let calendar: Calendar
    let paneBorder: Color

    @Environment(\.colorScheme) private var colorScheme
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
        Menu {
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
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "calendar")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(state.comparePreset.label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(pillBackground, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(paneBorder, lineWidth: 0.6)
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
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
                    .background(pillBackground, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(paneBorder, lineWidth: 0.6)
                    }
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
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(pillBackground, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(paneBorder, lineWidth: 0.6)
            }
        }
        .buttonStyle(.plain)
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
        HStack(spacing: 2) {
            metricPill(title: L("Cost"), target: .cost)
            metricPill(title: L("Tokens"), target: .tokens)
        }
        .padding(2)
        .background(
            colorScheme == .dark ? Color.black.opacity(0.32) : Color.black.opacity(0.05),
            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(paneBorder, lineWidth: 0.6)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func metricPill(title: String, target: ComparisonMetric) -> some View {
        let isSelected = state.compareMetric == target
        return Button {
            state.compareMetric = target
        } label: {
            Text(title)
                .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? .primary : .secondary)
                .lineLimit(1)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    isSelected
                        ? (colorScheme == .dark ? Color.white.opacity(0.14) : Color.white)
                        : Color.clear,
                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
    }

    private var pillBackground: Color {
        colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.05)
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

/// Dismissible orange pill showing a single spike day or custom date range in Sessions mode.
struct SessionExplorerDismissibleDatePill: View {
    let label: String
    let onClear: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        HStack(spacing: 5) {
            Text(label)
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(Color.orange)
                .lineLimit(1)
            Button(action: onClear) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help(L("Clear date filter"))
            .accessibilityLabel(L("Clear date filter"))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color.orange.opacity(colorScheme == .dark ? 0.14 : 0.10), in: shape)
        .overlay { shape.strokeBorder(Color.orange.opacity(0.32), lineWidth: 0.6) }
        .fixedSize(horizontal: true, vertical: false)
    }
}
