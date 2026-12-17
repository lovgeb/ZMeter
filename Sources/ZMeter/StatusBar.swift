import SwiftUI
import ZMeterCore

struct StatusBarQuotaItem: Equatable, Identifiable {
    var id: String { quota.canonicalKey }
    let quota: ProviderQuota
    let style: StatusBarProviderStyle
}

struct StatusBarQuotaMode: Equatable {
    let items: [StatusBarQuotaItem]
    let placeholderStyle: StatusBarProviderStyle

    init(items: [StatusBarQuotaItem], placeholderStyle: StatusBarProviderStyle = .rainbowRings) {
        self.items = Array(items.prefix(QuotaDisplaySettings.maxStatusBarProviders))
        self.placeholderStyle = placeholderStyle
    }

    var displayedQuotas: [ProviderQuota] {
        items.map(\.quota)
    }

    var hasMixedStyles: Bool {
        Set(items.map(\.style)).count > 1
    }

    var uniformStyle: StatusBarProviderStyle? {
        if items.isEmpty { return placeholderStyle }
        let styles = Set(items.map(\.style))
        return styles.count == 1 ? items[0].style : nil
    }

    static func rings(
        _ quotas: [ProviderQuota],
        style: StatusBarRingStyle = .rainbowSegments
    ) -> StatusBarQuotaMode {
        let itemStyle = StatusBarProviderStyle(quotaStyle: .rings, ringStyle: style)
        return StatusBarQuotaMode(
            items: quotas.prefix(QuotaDisplaySettings.maxStatusBarProviders).map {
                StatusBarQuotaItem(quota: $0, style: itemStyle)
            },
            placeholderStyle: itemStyle
        )
    }

    static func bars(_ quotas: [ProviderQuota]) -> StatusBarQuotaMode {
        StatusBarQuotaMode(
            items: quotas.prefix(QuotaDisplaySettings.maxStatusBarProviders).map {
                StatusBarQuotaItem(quota: $0, style: .bars)
            },
            placeholderStyle: .bars
        )
    }

    static func resolve(
        from quotas: [ProviderQuota],
        settings: QuotaDisplaySettings = .default,
        context: QuotaDefaultContext = .empty
    ) -> StatusBarQuotaMode {
        let selected = Array(
            settings.resolvedStatusBarQuotas(from: quotas, context: context)
                .prefix(QuotaDisplaySettings.maxStatusBarProviders)
        )
        let items = selected.map { quota in
            StatusBarQuotaItem(
                quota: quota,
                style: settings.resolvedStyle(forProvider: quota.canonicalKey)
            )
        }
        return StatusBarQuotaMode(
            items: items,
            placeholderStyle: settings.defaultProviderStyle
        )
    }
}

extension StatusBarProviderStyle {
    var shortTitle: String {
        shortTitle(chinese: prefersChinese)
    }

    func shortTitle(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .rainbowRings: return L("7-Day", chinese: chinese)
        case .progressiveRings: return L("7-Fill", chinese: chinese)
        case .monochromeRings: return L("Classic rings short", chinese: chinese)
        case .bars: return L("Bars", chinese: chinese)
        }
    }

    var menuTitle: String {
        menuTitle(chinese: prefersChinese)
    }

    func menuTitle(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .rainbowRings: return L("Rings · 7-Day", chinese: chinese)
        case .progressiveRings: return L("Rings · 7-Fill", chinese: chinese)
        case .monochromeRings: return L("Rings · Classic", chinese: chinese)
        case .bars: return L("Bars", chinese: chinese)
        }
    }

    func legend(
        orientation: StatusBarQuotaOrientation = .remaining,
        chinese: Bool = prefersChinese
    ) -> String {
        switch self {
        case .rainbowRings:
            return StatusBarRingStyle.rainbowSegments.legend(orientation: orientation, chinese: chinese)
        case .progressiveRings:
            return StatusBarRingStyle.progressiveRainbow.legend(orientation: orientation, chinese: chinese)
        case .monochromeRings:
            return StatusBarRingStyle.monochrome.legend(orientation: orientation, chinese: chinese)
        case .bars:
            return orientation == .used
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
        case .tokens: return L("Tokens", chinese: chinese)
        case .percent: return L("Readout percent", chinese: chinese)
        case .resetCountdown: return L("Readout reset", chinese: chinese)
        case .percentAndReset: return L("Readout percent and reset", chinese: chinese)
        case .iconOnly: return L("Readout icon only", chinese: chinese)
        }
    }
}

extension StatusBarQuotaOrientation {
    var shortTitle: String {
        shortTitle(chinese: prefersChinese)
    }

    func shortTitle(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .remaining: return L("Remaining", chinese: chinese)
        case .used: return L("Used", chinese: chinese)
        }
    }
}

extension StatusBarRingStyle {
    var shortTitle: String {
        switch self {
        case .rainbowSegments: return L("7-Day")
        case .progressiveRainbow: return L("7-Fill")
        case .monochrome: return L("Classic")
        }
    }

    func legend(
        orientation: StatusBarQuotaOrientation = .remaining,
        chinese: Bool = prefersChinese
    ) -> String {
        switch (self, orientation) {
        case (.rainbowSegments, .remaining):
            return L("Rings rainbow legend", chinese: chinese)
        case (.rainbowSegments, .used):
            return L("Rings rainbow used legend", chinese: chinese)
        case (.progressiveRainbow, .remaining):
            return L("Rings progressive legend", chinese: chinese)
        case (.progressiveRainbow, .used):
            return L("Rings progressive used legend", chinese: chinese)
        case (.monochrome, .remaining):
            return L("Rings legend", chinese: chinese)
        case (.monochrome, .used):
            return L("Rings used legend", chinese: chinese)
        }
    }
}

/// Reusable 1–3 provider gauge (concentric rings, vertical bars, or mixed
/// per-provider styles) shared by the menu bar item and the settings preview.
struct StatusBarQuotaGauge: View {
    let mode: StatusBarQuotaMode
    var isStale: Bool = false
    var quotaOrientation: StatusBarQuotaOrientation = .remaining
    var now: Date = Date()

    @Environment(\.colorScheme) private var colorScheme

    static func interItemSpacing(
        from previous: StatusBarProviderStyle,
        to next: StatusBarProviderStyle
    ) -> CGFloat {
        if previous.quotaStyle == .rings && next.quotaStyle == .rings {
            return 2.5
        }
        return 3.5
    }

    var body: some View {
        gaugeContent
            .opacity(isStale ? 0.45 : 1.0)
            .overlay(alignment: .bottomTrailing) {
                if isStale {
                    Circle()
                        .fill(ZColor.warning(for: colorScheme))
                        .frame(width: 5.5, height: 5.5)
                        .overlay {
                            Circle()
                                .stroke(
                                    colorScheme == .dark ? Color.black.opacity(0.75) : Color.white.opacity(0.9),
                                    lineWidth: 1
                                )
                        }
                        .offset(x: 1.5, y: 1.5)
                }
            }
    }

    @ViewBuilder
    private var gaugeContent: some View {
        let items = Array(mode.items.prefix(QuotaDisplaySettings.maxStatusBarProviders))
        if items.isEmpty {
            singleGauge(
                quota: nil,
                style: mode.placeholderStyle,
                compact: false
            )
        } else if items.count == 1, let single = items.first {
            singleGauge(
                quota: single.quota,
                style: single.style,
                compact: false
            )
        } else {
            HStack(alignment: .center, spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    if index > 0 {
                        Spacer()
                            .frame(width: Self.interItemSpacing(from: items[index - 1].style, to: item.style))
                    }
                    singleGauge(
                        quota: item.quota,
                        style: item.style,
                        compact: true
                    )
                }
            }
        }
    }

    @ViewBuilder
    private func singleGauge(
        quota: ProviderQuota?,
        style: StatusBarProviderStyle,
        compact: Bool
    ) -> some View {
        let session = quota?.sessionRemainingPercent
        let weekly = quota?.weeklyRemainingPercent
        switch style {
        case .rainbowRings:
            QuotaRings(
                session: session,
                weekly: weekly,
                ringStyle: .rainbowSegments,
                compact: compact,
                quotaOrientation: quotaOrientation,
                sessionResetsAt: quota?.sessionResetsAt,
                sessionWindowDuration: quota?.sessionWindowDuration,
                weeklyResetsAt: quota?.weeklyResetsAt,
                weeklyWindowDuration: quota?.weeklyWindowDuration,
                now: now
            )
            .frame(width: compact ? 16 : 17, height: compact ? 16 : 17)
        case .progressiveRings:
            QuotaRings(
                session: session,
                weekly: weekly,
                ringStyle: .progressiveRainbow,
                compact: compact,
                quotaOrientation: quotaOrientation,
                sessionResetsAt: quota?.sessionResetsAt,
                sessionWindowDuration: quota?.sessionWindowDuration,
                weeklyResetsAt: quota?.weeklyResetsAt,
                weeklyWindowDuration: quota?.weeklyWindowDuration,
                now: now
            )
            .frame(width: compact ? 16 : 17, height: compact ? 16 : 17)
        case .monochromeRings:
            QuotaRings(
                session: session,
                weekly: weekly,
                ringStyle: .monochrome,
                compact: compact,
                quotaOrientation: quotaOrientation,
                sessionResetsAt: quota?.sessionResetsAt,
                sessionWindowDuration: quota?.sessionWindowDuration,
                weeklyResetsAt: quota?.weeklyResetsAt,
                weeklyWindowDuration: quota?.weeklyWindowDuration,
                now: now
            )
            .frame(width: compact ? 16 : 17, height: compact ? 16 : 17)
        case .bars:
            QuotaBarPair(
                session: session,
                sessionPace: quota.flatMap { QuotaPaceCalculator.evaluateSession(for: $0, now: now) },
                weekly: weekly,
                weeklyPace: quota.flatMap { QuotaPaceCalculator.evaluateWeekly(for: $0, now: now) },
                quotaOrientation: quotaOrientation
            )
        }
    }
}

/// Compact 12×12 miniature preview of a `StatusBarProviderStyle` used inside
/// per-provider style selector pills.
struct StatusBarStyleGlyph: View {
    let style: StatusBarProviderStyle

    var body: some View {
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
                    miniBar(filledHeight: 8.5)
                    miniBar(filledHeight: 5.5)
                }
                .frame(width: 12, height: 11, alignment: .center)
            }
        }
        .frame(width: 12, height: 12, alignment: .center)
    }

    private func miniBar(filledHeight: CGFloat) -> some View {
        ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: 1.0)
                .fill(Color.secondary.opacity(0.35))
            RoundedRectangle(cornerRadius: 1.0)
                .fill(Color.primary)
                .frame(height: filledHeight)
        }
        .frame(width: 2.5, height: 11, alignment: .bottom)
    }
}

struct StatusBarContent: Equatable {
    let mode: StatusBarQuotaMode
    let formattedTodayTokens: String
    let readoutMode: StatusBarReadoutMode
    let quotaOrientation: StatusBarQuotaOrientation
    let statusBarNow: Date
    let quotaHealth: QuotaHealthState
    let lastSuccessfulQuotaFetch: Date?

    init(
        mode: StatusBarQuotaMode,
        formattedTodayTokens: String,
        readoutMode: StatusBarReadoutMode = .tokens,
        quotaOrientation: StatusBarQuotaOrientation = .remaining,
        statusBarNow: Date = .distantPast,
        quotaHealth: QuotaHealthState = QuotaHealthState(),
        lastSuccessfulQuotaFetch: Date? = nil
    ) {
        self.mode = mode
        self.formattedTodayTokens = formattedTodayTokens
        self.readoutMode = readoutMode
        self.quotaOrientation = quotaOrientation
        self.statusBarNow = statusBarNow
        if quotaHealth.isDegraded {
            // Normalize out popover-only `isDismissed` and healthy source timestamps so
            // dismissing the popover banner or unrelated refreshes never invalidate the menu bar.
            self.quotaHealth = QuotaHealthState(
                sources: quotaHealth.failedSources,
                isStale: quotaHealth.isStale,
                isDismissed: false
            )
            self.lastSuccessfulQuotaFetch = lastSuccessfulQuotaFetch
        } else {
            self.quotaHealth = QuotaHealthState()
            self.lastSuccessfulQuotaFetch = nil
        }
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

    func update(
        snapshot: UsageSnapshot?,
        quotas: [ProviderQuota],
        quotaSettings: QuotaDisplaySettings,
        context: QuotaDefaultContext = .empty,
        quotaHealth: QuotaHealthState = QuotaHealthState(),
        lastSuccessfulQuotaFetch: Date? = nil,
        statusBarNow: Date = .distantPast
    ) {
        let next = StatusBarContent(
            mode: StatusBarQuotaMode.resolve(
                from: quotas,
                settings: quotaSettings,
                context: context
            ),
            formattedTodayTokens: snapshot.map { Fmt.tokens($0.today.tokens) } ?? "—",
            readoutMode: quotaSettings.readoutMode,
            quotaOrientation: quotaSettings.quotaOrientation,
            statusBarNow: statusBarNow,
            quotaHealth: quotaHealth,
            lastSuccessfulQuotaFetch: lastSuccessfulQuotaFetch
        )
        if next != content {
            content = next
        }
    }
}

/// Menu bar item content: 5h/weekly quota indicator on the left
/// (1–3 providers in concentric rings or tightly paired vertical health bars)
/// and an optional single-line readout on the right.
struct StatusBarView: View {
    @ObservedObject var state: StatusBarState

    var body: some View {
        let content = state.content
        let readout = Self.readoutText(
            mode: content.mode,
            tokens: content.formattedTodayTokens,
            readoutMode: content.readoutMode,
            quotaOrientation: content.quotaOrientation,
            now: content.statusBarNow
        )
        HStack(alignment: .center, spacing: 5) {
            StatusBarQuotaGauge(
                mode: content.mode,
                isStale: content.quotaHealth.isDegraded,
                quotaOrientation: content.quotaOrientation,
                now: content.statusBarNow
            )
            if let readout {
                Text(readout)
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 4)
        .frame(maxHeight: .infinity, alignment: .center)
        .animation(nil, value: content.mode)
        .animation(nil, value: content.readoutMode)
        .animation(nil, value: content.quotaOrientation)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Self.accessibilityText(
            tokens: content.formattedTodayTokens,
            mode: content.mode,
            quotaOrientation: content.quotaOrientation,
            quotaHealth: content.quotaHealth,
            lastSuccessfulQuotaFetch: content.lastSuccessfulQuotaFetch,
            now: content.statusBarNow
        ))
    }

    static func readoutText(
        mode: StatusBarQuotaMode,
        tokens: String,
        readoutMode: StatusBarReadoutMode,
        quotaOrientation: StatusBarQuotaOrientation = .remaining,
        now: Date = Date()
    ) -> String? {
        switch readoutMode {
        case .iconOnly:
            return nil
        case .tokens:
            return tokens
        case .percent:
            let primary = mode.displayedQuotas.first
            let rawPercent = primary?.sessionRemainingPercent ?? primary?.weeklyRemainingPercent
            guard let pct = quotaOrientation.displayedPercent(fromRemaining: rawPercent)
                .flatMap(SafeNumerics.clampedRoundedPercent) else {
                return "—"
            }
            return "\(pct)%"
        case .resetCountdown:
            let primary = mode.displayedQuotas.first
            let resetDate = primary?.sessionResetsAt ?? primary?.weeklyResetsAt
            return Fmt.resetCountdown(until: resetDate, now: now) ?? "—"
        case .percentAndReset:
            let primary = mode.displayedQuotas.first
            let rawPercent = primary?.sessionRemainingPercent ?? primary?.weeklyRemainingPercent
            let percentPart = quotaOrientation.displayedPercent(fromRemaining: rawPercent)
                .flatMap(SafeNumerics.clampedRoundedPercent)
                .map { "\($0)%" }
            let resetDate = primary?.sessionResetsAt ?? primary?.weeklyResetsAt
            let resetPart = Fmt.resetCountdown(until: resetDate, now: now)
            switch (percentPart, resetPart) {
            case let (pct?, reset?):
                return "\(pct) · \(reset)"
            case let (pct?, nil):
                return pct
            case let (nil, reset?):
                return reset
            case (nil, nil):
                return "—"
            }
        }
    }

    static func accessibilityText(
        tokens: String,
        mode: StatusBarQuotaMode,
        quotaOrientation: StatusBarQuotaOrientation = .remaining,
        quotaHealth: QuotaHealthState = QuotaHealthState(),
        lastSuccessfulQuotaFetch: Date? = nil,
        now: Date = Date(),
        chinese: Bool = prefersChinese
    ) -> String {
        accessibilityText(
            tokens: tokens,
            quotas: mode.displayedQuotas,
            quotaOrientation: quotaOrientation,
            quotaHealth: quotaHealth,
            lastSuccessfulQuotaFetch: lastSuccessfulQuotaFetch,
            now: now,
            chinese: chinese
        )
    }

    static func accessibilityText(
        tokens: String,
        quotas: [ProviderQuota],
        quotaOrientation: StatusBarQuotaOrientation = .remaining,
        quotaHealth: QuotaHealthState = QuotaHealthState(),
        lastSuccessfulQuotaFetch: Date? = nil,
        now: Date = Date(),
        chinese: Bool = prefersChinese
    ) -> String {
        var parts = [chinese ? "ZMeter 今日 \(tokens) token" : "ZMeter today \(tokens) tokens"]
        for quota in quotas {
            var qParts: [String] = []
            if let pct = quotaOrientation.displayedPercent(fromRemaining: quota.sessionRemainingPercent)
                .flatMap(SafeNumerics.clampedRoundedPercent) {
                var text: String
                switch quotaOrientation {
                case .remaining:
                    text = chinese ? "5小时剩余 \(pct)%" : "5h \(pct)% remaining"
                case .used:
                    text = chinese ? "5小时已用 \(pct)%" : "5h \(pct)% used"
                }
                if let pace = QuotaPaceCalculator.evaluateSession(for: quota, now: now),
                   let summary = QuotaPaceFormatter.summaryFragment(for: pace, chinese: chinese) {
                    text += chinese ? "（\(summary)）" : " (\(summary))"
                }
                qParts.append(text)
            }
            if let pct = quotaOrientation.displayedPercent(fromRemaining: quota.weeklyRemainingPercent)
                .flatMap(SafeNumerics.clampedRoundedPercent) {
                var text: String
                switch quotaOrientation {
                case .remaining:
                    text = chinese ? "本周剩余 \(pct)%" : "weekly \(pct)% remaining"
                case .used:
                    text = chinese ? "本周已用 \(pct)%" : "weekly \(pct)% used"
                }
                if let pace = QuotaPaceCalculator.evaluateWeekly(for: quota, now: now),
                   let summary = QuotaPaceFormatter.summaryFragment(for: pace, chinese: chinese) {
                    text += chinese ? "（\(summary)）" : " (\(summary))"
                }
                qParts.append(text)
            }
            if !qParts.isEmpty {
                parts.append("\(quota.provider) " + qParts.joined(separator: ", "))
            }
        }
        if quotaHealth.isDegraded {
            var statusParts: [String] = [L("Quota stale", chinese: chinese)]
            if let age = QuotaHealthState.staleAgeLabel(since: lastSuccessfulQuotaFetch, now: now, chinese: chinese) {
                statusParts.append(age)
            }
            if quotaHealth.hasFailure {
                statusParts.append(quotaHealth.failureSummary(chinese: chinese))
            }
            parts.append(statusParts.joined(separator: ", "))
        }
        return parts.joined(separator: ", ")
    }
}

enum QuotaRingPalette {
    /// Seven ROYGBIV spectrum stops (index 0 = Red ... 6 = Violet),
    /// tuned for legibility on both Dark and Light menu bars.
    static func color(at index: Int, colorScheme: ColorScheme) -> Color {
        let clamped = ((index % 7) + 7) % 7
        let darkStops: [(Double, Double, Double)] = [
            (1.00, 0.27, 0.27), // Red
            (1.00, 0.60, 0.10), // Orange
            (1.00, 0.87, 0.12), // Yellow
            (0.20, 0.86, 0.42), // Green
            (0.18, 0.82, 0.96), // Cyan
            (0.26, 0.54, 1.00), // Blue
            (0.74, 0.38, 1.00), // Violet
        ]
        let lightStops: [(Double, Double, Double)] = [
            (0.90, 0.18, 0.20), // Red
            (0.94, 0.47, 0.04), // Orange
            (0.86, 0.68, 0.00), // Yellow
            (0.10, 0.68, 0.32), // Green
            (0.00, 0.62, 0.76), // Cyan
            (0.13, 0.42, 0.94), // Blue
            (0.58, 0.25, 0.92), // Violet
        ]
        let rgb = (colorScheme == .dark ? darkStops : lightStops)[clamped]
        return Color(red: rgb.0, green: rgb.1, blue: rgb.2)
    }

    static func dimmedOpacity(for colorScheme: ColorScheme) -> Double {
        colorScheme == .dark ? 0.24 : 0.20
    }
}

/// Concentric remaining-quota rings in the menu-bar battery's idiom:
/// outer = 5h session (label-color arc on gray track, unchanged),
/// inner = weekly quota rendered as 7-day rainbow segments, progressive
/// 7-color consumption fill, or classic monochrome arc.
struct QuotaRings: View {
    struct QuotaRingSegmentSpec: Equatable {
        let index: Int
        let colorIndex: Int
        let start: Double
        let end: Double
        let activeFraction: Double
    }

    struct ProgressiveRingSpec: Equatable {
        let unusedEnd: Double
        let segments: [QuotaRingSegmentSpec]
    }

    struct RainbowRingMetrics: Equatable {
        let outerInset: CGFloat
        let outerLineWidth: CGFloat
        let innerInset: CGFloat
        let innerLineWidth: CGFloat
        let segmentGap: Double

        func outerInnerEdgeRadius(diameter: CGFloat) -> CGFloat {
            diameter / 2 - outerInset - outerLineWidth / 2
        }

        func innerOuterEdgeRadius(diameter: CGFloat) -> CGFloat {
            diameter / 2 - innerInset + innerLineWidth / 2
        }

        func hollowCenterRadius(diameter: CGFloat) -> CGFloat {
            diameter / 2 - innerInset - innerLineWidth / 2
        }

        func interRingGap(diameter: CGFloat) -> CGFloat {
            outerInnerEdgeRadius(diameter: diameter) - innerOuterEdgeRadius(diameter: diameter)
        }
    }

    static let dayCount = 7

    static func rainbowRingMetrics(compact: Bool) -> RainbowRingMetrics {
        if compact {
            return RainbowRingMetrics(
                outerInset: 0.5,
                outerLineWidth: 1.5,
                innerInset: 3.70,
                innerLineWidth: 2.90,
                segmentGap: 0.026
            )
        }
        return RainbowRingMetrics(
            outerInset: 0.5,
            outerLineWidth: 1.6,
            innerInset: 3.90,
            innerLineWidth: 3.20,
            segmentGap: 0.024
        )
    }

    let session: Double?
    let weekly: Double?
    var ringStyle: StatusBarRingStyle = .rainbowSegments
    var compact: Bool = false
    var quotaOrientation: StatusBarQuotaOrientation = .remaining
    var sessionResetsAt: Date? = nil
    var sessionWindowDuration: TimeInterval? = nil
    var weeklyResetsAt: Date? = nil
    var weeklyWindowDuration: TimeInterval? = nil
    var now: Date = Date()

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func rainbowSegmentSpecs(weeklyPercent: Double?, gap: Double = 0.018) -> [QuotaRingSegmentSpec] {
        let epsilon = 1e-6
        let slot = 1.0 / Double(dayCount)
        let halfGap = min(max(gap, 0), slot * 0.45) / 2.0

        let remainingDays: Double? = {
            guard let weeklyPercent, weeklyPercent.isFinite else { return nil }
            let clamped = min(max(weeklyPercent / 100.0, 0), 1)
            var days = clamped * Double(dayCount)
            if days < epsilon { days = 0 }
            else if days > Double(dayCount) - epsilon { days = Double(dayCount) }
            return days
        }()

        return (0..<dayCount).map { i in
            let start = Double(i) * slot + halfGap
            let end = Double(i + 1) * slot - halfGap
            guard let remainingDays else {
                return QuotaRingSegmentSpec(
                    index: i,
                    colorIndex: i,
                    start: start,
                    end: end,
                    activeFraction: 0
                )
            }
            var active = min(max(remainingDays - Double(i), 0), 1)
            if active < epsilon { active = 0 }
            else if active > 1.0 - epsilon { active = 1.0 }
            if i == 0 && remainingDays > epsilon && active < 0.18 {
                active = 0.18
            }
            return QuotaRingSegmentSpec(
                index: i,
                colorIndex: i,
                start: start,
                end: end,
                activeFraction: active
            )
        }
    }

    static func progressiveUsedSpecs(weeklyPercent: Double?) -> ProgressiveRingSpec {
        let epsilon = 1e-6
        guard let weeklyPercent, weeklyPercent.isFinite else {
            return ProgressiveRingSpec(unusedEnd: 1.0, segments: [])
        }
        var remaining = min(max(weeklyPercent / 100.0, 0), 1)
        if remaining < epsilon { remaining = 0 }
        else if remaining > 1.0 - epsilon { remaining = 1.0 }

        var used = 1.0 - remaining
        if used < epsilon { used = 0 }
        else if used > 1.0 - epsilon { used = 1.0 }
        let unusedEnd = 1.0 - used

        let slot = 1.0 / Double(dayCount)
        let usedDays = used * Double(dayCount)
        var specs: [QuotaRingSegmentSpec] = []
        for i in 0..<dayCount {
            var segUsed = min(max(usedDays - Double(i), 0), 1)
            if segUsed < epsilon { segUsed = 0 }
            else if segUsed > 1.0 - epsilon { segUsed = 1.0 }
            if segUsed > epsilon {
                let slotEnd = (i == 0) ? 1.0 : Double(dayCount - i) * slot
                let start = (i == dayCount - 1 && segUsed >= 1.0)
                    ? 0.0
                    : max(0.0, slotEnd - segUsed * slot)
                specs.append(
                    QuotaRingSegmentSpec(
                        index: i,
                        colorIndex: (dayCount - 1) - i,
                        start: start,
                        end: slotEnd,
                        activeFraction: segUsed
                    )
                )
            }
        }
        return ProgressiveRingSpec(unusedEnd: unusedEnd, segments: specs)
    }

    var body: some View {
        let metrics = Self.rainbowRingMetrics(compact: compact)
        let sessionPace = QuotaPaceCalculator.evaluate(
            remainingPercent: session,
            resetsAt: sessionResetsAt,
            windowDuration: sessionWindowDuration,
            now: now
        )
        ZStack {
            ring(
                inset: metrics.outerInset,
                lineWidth: metrics.outerLineWidth,
                percent: quotaOrientation.displayedPercent(fromRemaining: session),
                elapsedFraction: sessionPace?.hasElapsedMarker == true ? sessionPace?.elapsedFraction : nil
            )
            innerWeeklyRing
        }
    }

    @ViewBuilder
    private var innerWeeklyRing: some View {
        switch ringStyle {
        case .monochrome:
            let weeklyPace = QuotaPaceCalculator.evaluate(
                remainingPercent: weekly,
                resetsAt: weeklyResetsAt,
                windowDuration: weeklyWindowDuration,
                now: now
            )
            ring(
                inset: compact ? 3.1 : 3.2,
                lineWidth: compact ? 1.3 : 1.4,
                percent: quotaOrientation.displayedPercent(fromRemaining: weekly),
                elapsedFraction: weeklyPace?.hasElapsedMarker == true ? weeklyPace?.elapsedFraction : nil
            )
        case .rainbowSegments:
            rainbowSegmentsRing
        case .progressiveRainbow:
            progressiveRainbowRing
        }
    }

    @ViewBuilder
    private var rainbowSegmentsRing: some View {
        let metrics = Self.rainbowRingMetrics(compact: compact)
        let inset = metrics.innerInset
        let lineWidth = metrics.innerLineWidth
        let gap = metrics.segmentGap
        let specs = Self.rainbowSegmentSpecs(weeklyPercent: weekly, gap: gap)
        let hasQuota = weekly != nil
        let dimAlpha = QuotaRingPalette.dimmedOpacity(for: colorScheme)

        ZStack {
            ForEach(specs, id: \.index) { spec in
                let segmentColor = hasQuota
                    ? QuotaRingPalette.color(at: spec.colorIndex, colorScheme: colorScheme)
                    : Color.secondary
                let trackOpacity = hasQuota ? dimAlpha : 0.22
                Circle()
                    .trim(from: spec.start, to: spec.end)
                    .stroke(
                        segmentColor.opacity(trackOpacity),
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .butt)
                    )
                    .rotationEffect(.degrees(-90))
                if hasQuota && spec.activeFraction > 0 {
                    let activeEnd = spec.start + (spec.end - spec.start) * spec.activeFraction
                    Circle()
                        .trim(from: spec.start, to: activeEnd)
                        .stroke(
                            segmentColor,
                            style: StrokeStyle(lineWidth: lineWidth, lineCap: .butt)
                        )
                        .rotationEffect(.degrees(-90))
                }
            }
        }
        .animation(ZMotion.state(reduceMotion: reduceMotion), value: weekly)
        .padding(inset)
    }

    @ViewBuilder
    private var progressiveRainbowRing: some View {
        let metrics = Self.rainbowRingMetrics(compact: compact)
        let inset = metrics.innerInset
        let lineWidth = metrics.innerLineWidth
        let segments = Self.progressiveUsedSpecs(weeklyPercent: weekly).segments
        ZStack {
            Color.clear
            ForEach(Array(segments.enumerated()), id: \.element.index) { offset, spec in
                let drawEnd = (offset > 0) ? min(1.0, spec.end + 0.002) : spec.end
                Circle()
                    .trim(from: spec.start, to: drawEnd)
                    .stroke(
                        QuotaRingPalette.color(at: spec.colorIndex, colorScheme: colorScheme),
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .butt)
                    )
                    .rotationEffect(.degrees(-90))
            }
        }
        .animation(ZMotion.state(reduceMotion: reduceMotion), value: weekly)
        .padding(inset)
    }

    @ViewBuilder
    private func ring(
        inset: CGFloat,
        lineWidth: CGFloat,
        percent: Double?,
        elapsedFraction: Double? = nil
    ) -> some View {
        let hasQuota = percent != nil
        let fraction = max(0, min(1, (percent ?? 0) / 100))
        ZStack {
            Circle()
                .stroke(Color.secondary.opacity(hasQuota ? 0.45 : 0.22), lineWidth: lineWidth)
            if hasQuota {
                Circle()
                    .trim(from: 0, to: fraction)
                    .stroke(Color.primary, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(ZMotion.state(reduceMotion: reduceMotion), value: fraction)
            }
            if let elapsedFraction,
               elapsedFraction >= QuotaPaceCalculator.minElapsedFraction,
               elapsedFraction <= 0.995 {
                GeometryReader { geo in
                    let radius = min(geo.size.width, geo.size.height) / 2.0
                    let angle = (elapsedFraction * 2.0 * .pi) - (.pi / 2.0)
                    let tickX = (geo.size.width / 2.0) + cos(angle) * radius
                    let tickY = (geo.size.height / 2.0) + sin(angle) * radius
                    Capsule()
                        .fill(colorScheme == .dark ? Color.white : Color.black)
                        .frame(width: 1.1, height: lineWidth + 1.2)
                        .rotationEffect(.radians(angle + .pi / 2.0))
                        .position(x: tickX, y: tickY)
                }
            }
        }
        .padding(inset)
    }
}

/// Single tightly paired vertical bar gauge (`[5h | weekly]`) for one provider.
struct QuotaBarPair: View {
    let session: Double?
    var sessionPace: QuotaPaceAssessment? = nil
    let weekly: Double?
    var weeklyPace: QuotaPaceAssessment? = nil
    var quotaOrientation: StatusBarQuotaOrientation = .remaining

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(alignment: .bottom, spacing: 1.5) {
            verticalBar(percent: session, pace: sessionPace)
            verticalBar(percent: weekly, pace: weeklyPace)
        }
        .frame(height: QuotaBars.barHeight, alignment: .bottom)
    }

    private func barFillColor(pace: QuotaPaceAssessment?) -> Color {
        guard let pace, let tier = pace.tier else { return Color.primary }
        switch tier {
        case .runningHot:
            return ZColor.critical(for: colorScheme)
        case .onTrack:
            if let ratio = pace.paceRatio, ratio > 1.0 {
                return ZColor.warning(for: colorScheme)
            }
            return ZColor.positive(for: colorScheme)
        case .roomToSpare:
            return ZColor.positive(for: colorScheme)
        }
    }

    private func verticalBar(percent: Double?, pace: QuotaPaceAssessment?) -> some View {
        let displayPercent = quotaOrientation.displayedPercent(fromRemaining: percent)
        let filled = QuotaBars.fillHeight(percent: displayPercent, totalHeight: QuotaBars.barHeight)
        let tickOffset = QuotaBars.elapsedTickOffset(
            elapsedFraction: pace?.elapsedFraction,
            totalHeight: QuotaBars.barHeight
        )
        let tickColor = colorScheme == .dark ? Color.white : Color.black
        let tickShadow = colorScheme == .dark ? Color.black.opacity(0.65) : Color.white.opacity(0.85)
        return ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: 1.2)
                .fill(Color.secondary.opacity(displayPercent != nil ? 0.35 : 0.20))
            RoundedRectangle(cornerRadius: 1.2)
                .fill(barFillColor(pace: pace))
                .frame(height: filled)
                .opacity(filled > 0 ? 1 : 0)
                .animation(ZMotion.micro(reduceMotion: reduceMotion), value: filled)
            if let tickOffset {
                Rectangle()
                    .fill(tickColor)
                    .frame(width: QuotaBars.barWidth + 1, height: 1)
                    .shadow(color: tickShadow, radius: 0.5, x: 0, y: 0)
                    .offset(y: -(tickOffset - 0.5))
            }
        }
        .frame(width: QuotaBars.barWidth, height: QuotaBars.barHeight, alignment: .bottom)
    }
}

/// Tightly paired vertical bar gauges when 1–3 providers report 5h/weekly quotas:
/// each provider renders a `[5h | weekly]` pair side-by-side with optional elapsed-time ticks.
struct QuotaBars: View {
    let quotas: [ProviderQuota]
    var quotaOrientation: StatusBarQuotaOrientation = .remaining
    var now: Date = Date()

    static let barWidth: CGFloat = 3
    static let barHeight: CGFloat = 15

    static func fillHeight(
        percent: Double?,
        totalHeight: CGFloat = barHeight,
        minPositiveHeight: CGFloat = 2
    ) -> CGFloat {
        guard let percent, percent.isFinite, percent > 0, totalHeight > 0 else { return 0 }
        let clamped = min(max(percent, 0), 100)
        return min(totalHeight, max(minPositiveHeight, CGFloat(clamped / 100.0) * totalHeight))
    }

    /// Distance from the bottom of the vertical bar for the elapsed-time tick marker.
    static func elapsedTickOffset(
        elapsedFraction: Double?,
        totalHeight: CGFloat = barHeight
    ) -> CGFloat? {
        guard let elapsedFraction,
              elapsedFraction.isFinite,
              elapsedFraction >= QuotaPaceCalculator.minElapsedFraction,
              elapsedFraction <= 0.995,
              totalHeight > 2 else {
            return nil
        }
        let raw = CGFloat(elapsedFraction) * totalHeight
        return min(max(1, raw), totalHeight - 1)
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 3.5) {
            if quotas.isEmpty {
                QuotaBarPair(session: nil, weekly: nil, quotaOrientation: quotaOrientation)
            } else {
                ForEach(Array(quotas.prefix(QuotaDisplaySettings.maxStatusBarProviders))) { quota in
                    QuotaBarPair(
                        session: quota.sessionRemainingPercent,
                        sessionPace: QuotaPaceCalculator.evaluateSession(for: quota, now: now),
                        weekly: quota.weeklyRemainingPercent,
                        weeklyPace: QuotaPaceCalculator.evaluateWeekly(for: quota, now: now),
                        quotaOrientation: quotaOrientation
                    )
                }
            }
        }
        .frame(height: Self.barHeight, alignment: .bottom)
    }
}
