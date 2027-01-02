import SwiftUI
import ZMeterCore
import ZMeterShared

extension StatusBarProviderStyle {
    var shortTitle: String {
        shortTitle(chinese: prefersChinese)
    }

    func shortTitle(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .rainbowRings: L("Segmented", chinese: chinese)
        case .progressiveRings: L("Progressive", chinese: chinese)
        case .monochromeRings: L("Classic rings short", chinese: chinese)
        case .bars: L("Color bars short", chinese: chinese)
        case .monochromeBars: L("Monochrome bars short", chinese: chinese)
        }
    }

    var menuTitle: String {
        menuTitle(chinese: prefersChinese)
    }

    func menuTitle(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .rainbowRings: L("Rings · Segmented", chinese: chinese)
        case .progressiveRings: L("Rings · Progressive", chinese: chinese)
        case .monochromeRings: L("Rings · Classic", chinese: chinese)
        case .bars: L("Bars · Color", chinese: chinese)
        case .monochromeBars: L("Bars · Classic", chinese: chinese)
        }
    }

    func legend(
        orientation: StatusBarQuotaOrientation = .remaining,
        chinese: Bool = prefersChinese
    ) -> String {
        switch self {
        case .rainbowRings:
            StatusBarRingStyle.rainbowSegments.legend(orientation: orientation, chinese: chinese)
        case .progressiveRings:
            StatusBarRingStyle.progressiveRainbow.legend(orientation: orientation, chinese: chinese)
        case .monochromeRings:
            StatusBarRingStyle.monochrome.legend(orientation: orientation, chinese: chinese)
        case .bars, .monochromeBars:
            orientation == .used
                ? L("Bars used legend", chinese: chinese)
                : L("Bars legend", chinese: chinese)
        }
    }
}

extension StatusBarReadoutMode {
    var shortTitle: String {
        shortTitle(chinese: prefersChinese)
    }

    func shortTitle(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .tokens: L("Tokens", chinese: chinese)
        case .percent: L("Readout percent", chinese: chinese)
        case .resetCountdown: L("Readout reset", chinese: chinese)
        case .percentAndReset: L("Readout percent and reset", chinese: chinese)
        case .spend: L("Readout spend", chinese: chinese)
        case .iconOnly: L("Readout icon only", chinese: chinese)
        }
    }
}

extension StatusBarQuotaOrientation {
    var shortTitle: String {
        shortTitle(chinese: prefersChinese)
    }

    func shortTitle(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .remaining: L("Remaining", chinese: chinese)
        case .used: L("Used", chinese: chinese)
        }
    }
}

extension StatusBarRingStyle {
    var shortTitle: String {
        switch self {
        case .rainbowSegments: L("Segmented")
        case .progressiveRainbow: L("Progressive")
        case .monochrome: L("Classic")
        }
    }

    func legend(
        orientation: StatusBarQuotaOrientation = .remaining,
        chinese: Bool = prefersChinese
    ) -> String {
        switch (self, orientation) {
        case (.rainbowSegments, .remaining):
            L("Rings rainbow legend", chinese: chinese)
        case (.rainbowSegments, .used):
            L("Rings rainbow used legend", chinese: chinese)
        case (.progressiveRainbow, .remaining):
            L("Rings progressive legend", chinese: chinese)
        case (.progressiveRainbow, .used):
            L("Rings progressive used legend", chinese: chinese)
        case (.monochrome, .remaining):
            L("Rings legend", chinese: chinese)
        case (.monochrome, .used):
            L("Rings used legend", chinese: chinese)
        }
    }
}

/// Compact 12×12 miniature preview of a `StatusBarProviderStyle` used inside
/// per-provider style selector pills.
struct StatusBarStyleGlyph: View {
    let style: StatusBarProviderStyle
    var highContrastStatusColors: Bool?
    var statusColorOverrides: StatusColorOverrides?
    var contrastOverride: ColorSchemeContrast?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.statusColorPreferences) private var environmentStatusColorPreferences

    private var resolvedPreferences: StatusColorPreferences {
        StatusColorPreferences(
            highContrast: highContrastStatusColors ?? environmentStatusColorPreferences.highContrast,
            overrides: statusColorOverrides ?? environmentStatusColorPreferences.overrides
        )
    }

    var body: some View {
        let preferences = resolvedPreferences
        let useHighContrast = preferences.effectiveHighContrast(for: contrastOverride ?? colorSchemeContrast)
        Group {
            switch style {
            case .rainbowRings:
                QuotaRings(session: 75, weekly: 45, ringStyle: .rainbowSegments, compact: true)
                    .frame(width: 16, height: 16)
                    .scaleEffect(12.0 / 16.0)
            case .progressiveRings:
                QuotaRings(session: 75, weekly: 45, ringStyle: .progressiveRainbow, compact: true)
                    .frame(width: 16, height: 16)
                    .scaleEffect(12.0 / 16.0)
            case .monochromeRings:
                QuotaRings(session: 75, weekly: 45, ringStyle: .monochrome, compact: true)
                    .frame(width: 16, height: 16)
                    .scaleEffect(12.0 / 16.0)
            case .bars:
                HStack(alignment: .bottom, spacing: 1.5) {
                    miniBar(
                        filledHeight: 8.5,
                        fill: SharedQuotaColors.positive(
                            for: colorScheme,
                            highContrast: useHighContrast,
                            overrides: preferences.overrides
                        )
                    )
                    miniBar(
                        filledHeight: 5.5,
                        fill: SharedQuotaColors.warning(
                            for: colorScheme,
                            highContrast: useHighContrast,
                            overrides: preferences.overrides
                        )
                    )
                }
                .frame(width: 12, height: 11, alignment: .center)
            case .monochromeBars:
                HStack(alignment: .bottom, spacing: 1.5) {
                    miniBar(filledHeight: 8.5, fill: .primary)
                    miniBar(filledHeight: 5.5, fill: .primary)
                }
                .frame(width: 12, height: 11, alignment: .center)
            }
        }
        .frame(width: 12, height: 12, alignment: .center)
    }

    private func miniBar(filledHeight: CGFloat, fill: Color) -> some View {
        ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: 1.0)
                .fill(Color.secondary.opacity(0.35))
            RoundedRectangle(cornerRadius: 1.0)
                .fill(fill)
                .frame(height: filledHeight)
        }
        .frame(width: 2.5, height: 11, alignment: .bottom)
    }
}

struct StatusBarContent: Equatable {
    let mode: StatusBarQuotaMode
    let layoutMode: StatusBarLayoutMode
    let showsMonogramForSingleItem: Bool
    let formattedTodayTokens: String
    let formattedSpendReadout: String
    let spendAccessibilitySummary: String?
    let readoutMode: StatusBarReadoutMode
    let readoutLayout: StatusBarReadoutLayout
    let providerReadoutLayouts: [String: StatusBarReadoutLayout]
    let quotaOrientation: StatusBarQuotaOrientation
    let resetTimeDisplayStyle: ResetTimeDisplayStyle
    let paceSchedule: QuotaPaceSchedule
    let readoutText: String?
    let stackedRowReadouts: [String]?
    let accessibilityText: String
    let paceReferenceDate: Date
    let quotaHealth: QuotaHealthState
    let lastSuccessfulQuotaFetch: Date?
    let providerStatuses: [String: ProviderServiceStatus]
    let allQuotas: [ProviderQuota]
    let hidePersonalInfo: Bool
    let highContrastStatusColors: Bool
    let statusColorOverrides: StatusColorOverrides

    var statusColorPreferences: StatusColorPreferences {
        StatusColorPreferences(
            highContrast: highContrastStatusColors,
            overrides: statusColorOverrides
        )
    }

    var activeReadoutLayout: StatusBarReadoutLayout {
        StatusBarView.resolvedLayout(
            for: mode.items.first,
            baseLayout: readoutLayout,
            providerLayouts: providerReadoutLayouts
        )
    }

    var showsGauge: Bool {
        activeReadoutLayout.includesGauge || readoutText == nil
    }

    init(
        mode: StatusBarQuotaMode,
        layoutMode: StatusBarLayoutMode = .mergedHorizontal,
        showsMonogramForSingleItem: Bool = false,
        formattedTodayTokens: String,
        formattedSpendReadout: String = "—",
        spendAccessibilitySummary: String? = nil,
        readoutMode: StatusBarReadoutMode = .tokens,
        readoutLayout: StatusBarReadoutLayout? = nil,
        providerReadoutLayouts: [String: StatusBarReadoutLayout] = [:],
        quotaOrientation: StatusBarQuotaOrientation = .remaining,
        resetTimeDisplayStyle: ResetTimeDisplayStyle = .countdown,
        paceSchedule: QuotaPaceSchedule? = nil,
        statusBarNow: Date = .distantPast,
        quotaHealth: QuotaHealthState = QuotaHealthState(),
        lastSuccessfulQuotaFetch: Date? = nil,
        providerStatuses: [String: ProviderServiceStatus] = [:],
        allQuotas: [ProviderQuota] = [],
        hidePersonalInfo: Bool = false,
        highContrastStatusColors: Bool = false,
        statusColorOverrides: StatusColorOverrides = .empty
    ) {
        self.mode = mode
        self.layoutMode = layoutMode
        self.showsMonogramForSingleItem = showsMonogramForSingleItem
        self.formattedTodayTokens = formattedTodayTokens
        self.formattedSpendReadout = formattedSpendReadout
        self.spendAccessibilitySummary = spendAccessibilitySummary
        self.readoutMode = readoutMode
        let resolvedLayout = (readoutLayout ?? StatusBarReadoutLayout.preset(for: readoutMode)).sanitized
        self.readoutLayout = resolvedLayout
        self.providerReadoutLayouts = providerReadoutLayouts
        self.quotaOrientation = quotaOrientation
        self.resetTimeDisplayStyle = resetTimeDisplayStyle
        let resolvedSchedule = (paceSchedule ?? mode.paceSchedule).sanitized
        self.paceSchedule = resolvedSchedule
        paceReferenceDate = statusBarNow
        let normalizedHealth = quotaHealth.isDegraded
            ? QuotaHealthState(sources: quotaHealth.failedSources, isStale: quotaHealth.isStale, isDismissed: false)
            : QuotaHealthState()
        let normalizedLastFetch: Date? = quotaHealth.isDegraded ? lastSuccessfulQuotaFetch : nil
        let activeIncidents = Self.normalizeActiveIncidents(providerStatuses)
        self.quotaHealth = normalizedHealth
        self.lastSuccessfulQuotaFetch = normalizedLastFetch
        self.providerStatuses = activeIncidents
        self.allQuotas = allQuotas
        self.hidePersonalInfo = hidePersonalInfo
        self.highContrastStatusColors = highContrastStatusColors
        self.statusColorOverrides = statusColorOverrides.sanitized
        let evaluationContext = StatusBarTokenEvaluationContext(
            tokens: formattedTodayTokens, spend: formattedSpendReadout, quotaOrientation: quotaOrientation,
            resetTimeDisplayStyle: resetTimeDisplayStyle, paceSchedule: resolvedSchedule, now: statusBarNow
        )
        readoutText = StatusBarView.readoutText(
            mode: mode, readoutLayout: resolvedLayout,
            providerReadoutLayouts: providerReadoutLayouts, context: evaluationContext
        )
        stackedRowReadouts = StatusBarView.stackedRowReadouts(
            mode: mode, layoutMode: layoutMode, readoutLayout: resolvedLayout,
            providerReadoutLayouts: providerReadoutLayouts, context: evaluationContext
        )
        accessibilityText = StatusBarView.accessibilityText(
            tokens: formattedTodayTokens, mode: mode, allQuotas: allQuotas, hidePersonalInfo: hidePersonalInfo,
            quotaOrientation: quotaOrientation, paceSchedule: resolvedSchedule, quotaHealth: normalizedHealth,
            lastSuccessfulQuotaFetch: normalizedLastFetch, providerStatuses: activeIncidents,
            spendSummary: spendAccessibilitySummary, now: statusBarNow
        )
    }

    static func == (lhs: StatusBarContent, rhs: StatusBarContent) -> Bool {
        lhs.mode == rhs.mode
            && lhs.layoutMode == rhs.layoutMode
            && lhs.showsMonogramForSingleItem == rhs.showsMonogramForSingleItem
            && lhs.formattedTodayTokens == rhs.formattedTodayTokens
            && lhs.formattedSpendReadout == rhs.formattedSpendReadout
            && lhs.spendAccessibilitySummary == rhs.spendAccessibilitySummary
            && lhs.readoutMode == rhs.readoutMode
            && lhs.readoutLayout == rhs.readoutLayout
            && lhs.providerReadoutLayouts == rhs.providerReadoutLayouts
            && lhs.quotaOrientation == rhs.quotaOrientation
            && lhs.resetTimeDisplayStyle == rhs.resetTimeDisplayStyle
            && lhs.paceSchedule == rhs.paceSchedule
            && lhs.readoutText == rhs.readoutText
            && lhs.stackedRowReadouts == rhs.stackedRowReadouts
            && lhs.accessibilityText == rhs.accessibilityText
            && lhs.quotaHealth == rhs.quotaHealth
            && lhs.lastSuccessfulQuotaFetch == rhs.lastSuccessfulQuotaFetch
            && lhs.providerStatuses == rhs.providerStatuses
            && lhs.hidePersonalInfo == rhs.hidePersonalInfo
            && lhs.highContrastStatusColors == rhs.highContrastStatusColors
            && lhs.statusColorOverrides == rhs.statusColorOverrides
    }
}

@MainActor
final class StatusBarState: ObservableObject {
    @Published private(set) var content: StatusBarContent

    init(
        content: StatusBarContent = StatusBarContent(
            mode: StatusBarQuotaMode(items: []),
            formattedTodayTokens: "—"
        )
    ) {
        self.content = content
    }

    @discardableResult
    func update(
        snapshot: UsageSnapshot?,
        quotas: [ProviderQuota],
        quotaSettings: QuotaDisplaySettings,
        context: QuotaDefaultContext = .empty,
        quotaHealth: QuotaHealthState = QuotaHealthState(),
        lastSuccessfulQuotaFetch: Date? = nil,
        providerStatuses: [String: ProviderServiceStatus] = [:],
        statusBarNow: Date = .distantPast,
        resolvedMode: StatusBarQuotaMode? = nil,
        currencyContext: CurrencyDisplayContext = .usdFallback
    ) -> Bool {
        let mode = resolvedMode ?? StatusBarQuotaMode.resolve(
            from: quotas,
            settings: quotaSettings,
            context: context,
            now: statusBarNow == .distantPast ? Date() : statusBarNow
        )
        let todaySpendUSD = snapshot?.today.estimatedCostUSD
        let monthSpendUSD = snapshot?.period(.month).estimatedCostUSD
        let formattedSpend = SpendBudgetFormatter.menuBarReadout(
            todaySpendUSD: todaySpendUSD,
            monthSpendUSD: monthSpendUSD,
            settings: quotaSettings,
            currencyContext: currencyContext
        )
        let spendSummary = SpendBudgetFormatter.menuBarAccessibilitySummary(
            todaySpendUSD: todaySpendUSD,
            monthSpendUSD: monthSpendUSD,
            settings: quotaSettings,
            currencyContext: currencyContext
        )
        let next = StatusBarContent(
            mode: mode,
            layoutMode: quotaSettings.statusBarLayoutMode,
            formattedTodayTokens: snapshot.map { Fmt.tokens($0.today.tokens) } ?? "—",
            formattedSpendReadout: formattedSpend,
            spendAccessibilitySummary: spendSummary,
            readoutMode: quotaSettings.readoutMode,
            readoutLayout: quotaSettings.effectiveReadoutLayout,
            providerReadoutLayouts: quotaSettings.providerReadoutLayouts,
            quotaOrientation: quotaSettings.quotaOrientation,
            resetTimeDisplayStyle: quotaSettings.resetTimeDisplayStyle,
            paceSchedule: quotaSettings.paceSchedule,
            statusBarNow: statusBarNow,
            quotaHealth: quotaHealth,
            lastSuccessfulQuotaFetch: lastSuccessfulQuotaFetch,
            providerStatuses: providerStatuses,
            allQuotas: quotas,
            hidePersonalInfo: quotaSettings.hidePersonalInfo,
            highContrastStatusColors: quotaSettings.highContrastStatusColors,
            statusColorOverrides: quotaSettings.statusColorOverrides
        )
        return update(content: next)
    }

    @discardableResult
    func update(content next: StatusBarContent) -> Bool {
        guard next != content else { return false }
        content = next
        return true
    }
}

/// Menu bar item content: 5h/weekly quota indicator on the left
/// (1–3 providers in concentric rings or tightly paired vertical health bars)
/// and an optional single-line readout on the right.
struct StatusBarView: View {
    @ObservedObject var state: StatusBarState

    var body: some View {
        let content = state.content
        let colorPreferences = content.statusColorPreferences
        Group {
            if let rows = content.stackedRowReadouts, rows.count == 2, content.mode.items.count == 2 {
                stackedRowsView(content: content, rows: rows)
            } else {
                HStack(alignment: .center, spacing: 5) {
                    if content.showsGauge {
                        StatusBarQuotaGauge(
                            mode: content.mode,
                            isStale: content.quotaHealth.isDegraded,
                            quotaOrientation: content.quotaOrientation,
                            paceSchedule: content.paceSchedule,
                            now: content.paceReferenceDate,
                            providerSeverities: content.providerStatuses.mapValues(\.severity),
                            layoutMode: .mergedHorizontal,
                            showMonogramForSingleItem: content.showsMonogramForSingleItem,
                            statusColorPreferences: colorPreferences
                        )
                    }
                    if let readout = content.readoutText {
                        Text(readout)
                            .font(.system(size: 12, weight: .medium).monospacedDigit())
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .fixedSize()
                    }
                }
            }
        }
        .statusColorPreferences(colorPreferences)
        .padding(.horizontal, 4)
        .frame(maxHeight: .infinity, alignment: .center)
        .animation(nil, value: content.mode)
        .animation(nil, value: content.layoutMode)
        .animation(nil, value: content.readoutMode)
        .animation(nil, value: content.readoutLayout)
        .animation(nil, value: content.providerReadoutLayouts)
        .animation(nil, value: content.quotaOrientation)
        .animation(nil, value: content.resetTimeDisplayStyle)
        .animation(nil, value: content.highContrastStatusColors)
        .animation(nil, value: content.statusColorOverrides)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(content.accessibilityText)
    }

    static func readoutText(
        mode: StatusBarQuotaMode,
        tokens: String,
        spend: String = "—",
        readoutMode: StatusBarReadoutMode,
        quotaOrientation: StatusBarQuotaOrientation = .remaining,
        resetTimeDisplayStyle: ResetTimeDisplayStyle = .countdown,
        now: Date = Date(),
        calendar: Calendar = .current,
        locale: Locale? = nil,
        chinese: Bool = prefersChinese
    ) -> String? {
        let context = StatusBarTokenEvaluationContext(
            tokens: tokens,
            spend: spend,
            quotaOrientation: quotaOrientation,
            resetTimeDisplayStyle: resetTimeDisplayStyle,
            paceSchedule: mode.paceSchedule,
            now: now,
            calendar: calendar,
            locale: locale,
            chinese: chinese
        )
        return readoutText(
            mode: mode,
            readoutLayout: StatusBarReadoutLayout.preset(for: readoutMode),
            context: context
        )
    }

    static func quotaItemReadout(
        for item: StatusBarQuotaItem?,
        readoutMode: StatusBarReadoutMode,
        quotaOrientation: StatusBarQuotaOrientation = .remaining,
        resetTimeDisplayStyle: ResetTimeDisplayStyle = .countdown,
        now: Date = Date(),
        calendar: Calendar = .current,
        locale: Locale? = nil,
        chinese: Bool = prefersChinese
    ) -> String {
        guard readoutMode.isPerProviderReadout else { return "—" }
        let context = StatusBarTokenEvaluationContext(
            quotaOrientation: quotaOrientation,
            resetTimeDisplayStyle: resetTimeDisplayStyle,
            now: now,
            calendar: calendar,
            locale: locale,
            chinese: chinese
        )
        return evaluateLayout(
            StatusBarReadoutLayout.preset(for: readoutMode),
            item: item,
            context: context
        ) ?? "—"
    }

    static func primaryPercentText(
        for primary: StatusBarQuotaItem?,
        quotaOrientation: StatusBarQuotaOrientation
    ) -> String? {
        let rawPercent: Double? = if primary?.limitingWindow == .weekly {
            primary?.quota.weeklyRemainingPercent ?? primary?.quota.sessionRemainingPercent
        } else {
            primary?.quota.sessionRemainingPercent ?? primary?.quota.weeklyRemainingPercent
        }
        return quotaOrientation.displayedPercent(fromRemaining: rawPercent)
            .flatMap(SafeNumerics.clampedRoundedPercent)
            .map { "\($0)%" }
    }

    static func primaryResetText(
        for primary: StatusBarQuotaItem?,
        style: ResetTimeDisplayStyle,
        now: Date = Date(),
        calendar: Calendar = .current,
        locale: Locale? = nil,
        chinese: Bool = prefersChinese
    ) -> String? {
        let resetDate: Date? = if primary?.limitingWindow == .weekly {
            primary?.quota.weeklyResetsAt ?? primary?.quota.sessionResetsAt
        } else {
            primary?.quota.sessionResetsAt ?? primary?.quota.weeklyResetsAt
        }
        return SharedDateFormatter.compactResetText(
            for: resetDate,
            style: style,
            now: now,
            calendar: calendar,
            locale: locale,
            chinese: chinese
        )
    }

    static func windowAccessibilityText(
        remainingPercent: Double?,
        label: (english: String, chinese: String),
        quotaOrientation: StatusBarQuotaOrientation,
        chinese: Bool,
        evaluatePace: () -> QuotaPaceAssessment?
    ) -> String? {
        let clampedPercent = quotaOrientation.displayedPercent(fromRemaining: remainingPercent)
            .flatMap(SafeNumerics.clampedRoundedPercent)
        guard let pct = clampedPercent else { return nil }
        var text: String = switch quotaOrientation {
        case .remaining:
            chinese ? "\(label.chinese)剩余 \(pct)%" : "\(label.english) \(pct)% remaining"
        case .used:
            chinese ? "\(label.chinese)已用 \(pct)%" : "\(label.english) \(pct)% used"
        }
        if let pace = evaluatePace(), let summary = QuotaPaceFormatter.summaryFragment(for: pace, chinese: chinese) {
            text += chinese ? "（\(summary)）" : " (\(summary))"
        }
        return text
    }

    static func quotaHealthAccessibilityPart(
        quotaHealth: QuotaHealthState,
        lastSuccessfulQuotaFetch: Date?,
        now: Date,
        chinese: Bool
    ) -> String? {
        guard quotaHealth.isDegraded else { return nil }
        var statusParts: [String] = [L("Quota stale", chinese: chinese)]
        if let age = QuotaHealthState.staleAgeLabel(since: lastSuccessfulQuotaFetch, now: now, chinese: chinese) {
            statusParts.append(age)
        }
        if quotaHealth.hasFailure {
            statusParts.append(quotaHealth.failureSummary(chinese: chinese))
        }
        return statusParts.joined(separator: ", ")
    }
}
