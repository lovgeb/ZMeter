import SwiftUI

enum StatusBarQuotaMode: Equatable {
    case rings([ProviderQuota], style: StatusBarRingStyle)
    case bars([ProviderQuota])

    var displayedQuotas: [ProviderQuota] {
        switch self {
        case .rings(let list, _), .bars(let list):
            return list
        }
    }

    static func resolve(
        from quotas: [ProviderQuota],
        settings: QuotaDisplaySettings = .default
    ) -> StatusBarQuotaMode {
        let selected = Array(
            settings.resolvedStatusBarQuotas(from: quotas)
                .prefix(QuotaDisplaySettings.maxStatusBarProviders)
        )
        switch settings.statusBarStyle {
        case .rings:
            return .rings(selected, style: settings.ringStyle)
        case .bars:
            return .bars(selected)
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

    func legend(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .rainbowSegments: return L("Rings rainbow legend", chinese: chinese)
        case .progressiveRainbow: return L("Rings progressive legend", chinese: chinese)
        case .monochrome: return L("Rings legend", chinese: chinese)
        }
    }
}

/// Reusable 1–3 provider gauge (concentric rings or tightly paired vertical
/// bars) shared by the menu bar item and the quota settings live preview.
struct StatusBarQuotaGauge: View {
    let mode: StatusBarQuotaMode
    var isStale: Bool = false

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        gaugeContent
            .opacity(isStale ? 0.45 : 1.0)
            .overlay(alignment: .bottomTrailing) {
                if isStale {
                    Circle()
                        .fill(ZColor.warning(for: colorScheme))
                        .frame(width: 5.5, height: 5.5)
                        .overlay(
                            Circle()
                                .stroke(
                                    colorScheme == .dark ? Color.black.opacity(0.75) : Color.white.opacity(0.9),
                                    lineWidth: 1
                                )
                        )
                        .offset(x: 1.5, y: 1.5)
                }
            }
    }

    @ViewBuilder
    private var gaugeContent: some View {
        switch mode {
        case .rings(let list, let style):
            if list.isEmpty {
                QuotaRings(session: nil, weekly: nil, ringStyle: style)
                    .frame(width: 17, height: 17)
            } else if list.count == 1, let single = list.first {
                QuotaRings(
                    session: single.sessionRemainingPercent,
                    weekly: single.weeklyRemainingPercent,
                    ringStyle: style
                )
                .frame(width: 17, height: 17)
            } else {
                HStack(alignment: .center, spacing: 2.5) {
                    ForEach(Array(list.prefix(QuotaDisplaySettings.maxStatusBarProviders))) { quota in
                        QuotaRings(
                            session: quota.sessionRemainingPercent,
                            weekly: quota.weeklyRemainingPercent,
                            ringStyle: style,
                            compact: true
                        )
                        .frame(width: 16, height: 16)
                    }
                }
            }
        case .bars(let list):
            QuotaBars(quotas: list)
        }
    }
}

/// Menu bar item content: remaining 5h/weekly quota indicator on the left
/// (1–3 providers in concentric rings or tightly paired vertical health bars)
/// and today's token total on the right.
struct StatusBarView: View {
    @EnvironmentObject var store: Store

    var body: some View {
        let mode = StatusBarQuotaMode.resolve(from: store.quotas, settings: store.quotaSettings)
        let tokens = store.snapshot.map { Fmt.tokens($0.today.tokens) } ?? "—"
        HStack(alignment: .center, spacing: 5) {
            StatusBarQuotaGauge(mode: mode, isStale: store.quotaHealth.isDegraded)
            Text(tokens)
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .lineLimit(1)
                .fixedSize()
        }
        .padding(.horizontal, 4)
        .frame(maxHeight: .infinity, alignment: .center)
        .animation(nil, value: store.quotaSettings.statusBarStyle)
        .animation(nil, value: store.quotaSettings.ringStyle)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Self.accessibilityText(
            tokens: tokens,
            mode: mode,
            quotaHealth: store.quotaHealth,
            lastSuccessfulQuotaFetch: store.lastSuccessfulQuotaFetch
        ))
    }

    static func accessibilityText(
        tokens: String,
        mode: StatusBarQuotaMode,
        quotaHealth: QuotaHealthState = QuotaHealthState(),
        lastSuccessfulQuotaFetch: Date? = nil,
        now: Date = Date(),
        chinese: Bool = prefersChinese
    ) -> String {
        var parts = [chinese ? "ZMeter 今日 \(tokens) token" : "ZMeter today \(tokens) tokens"]
        for quota in mode.displayedQuotas {
            var qParts: [String] = []
            if let s = quota.sessionRemainingPercent {
                qParts.append(chinese ? "5小时剩余 \(Int(s.rounded()))%" : "5h \(Int(s.rounded()))% remaining")
            }
            if let w = quota.weeklyRemainingPercent {
                qParts.append(chinese ? "本周剩余 \(Int(w.rounded()))%" : "weekly \(Int(w.rounded()))% remaining")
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

    static func progressiveUnusedBase(for colorScheme: ColorScheme) -> Color {
        Color.primary.opacity(colorScheme == .dark ? 0.34 : 0.28)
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

    static let dayCount = 7

    let session: Double?
    let weekly: Double?
    var ringStyle: StatusBarRingStyle = .rainbowSegments
    var compact: Bool = false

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
        ZStack {
            ring(inset: 0.5, lineWidth: compact ? 1.5 : 1.6, percent: session)
            innerWeeklyRing
        }
    }

    @ViewBuilder
    private var innerWeeklyRing: some View {
        switch ringStyle {
        case .monochrome:
            ring(inset: compact ? 3.1 : 3.2, lineWidth: compact ? 1.3 : 1.4, percent: weekly)
        case .rainbowSegments:
            rainbowSegmentsRing
        case .progressiveRainbow:
            progressiveRainbowRing
        }
    }

    @ViewBuilder
    private var rainbowSegmentsRing: some View {
        let inset: CGFloat = compact ? 3.05 : 3.15
        let lineWidth: CGFloat = compact ? 1.45 : 1.6
        let gap: Double = compact ? 0.022 : 0.018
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
        let inset: CGFloat = compact ? 3.05 : 3.15
        let lineWidth: CGFloat = compact ? 1.45 : 1.6
        if let weekly, weekly.isFinite {
            let state = Self.progressiveUsedSpecs(weeklyPercent: weekly)
            let baseColor = QuotaRingPalette.progressiveUnusedBase(for: colorScheme)
            ZStack {
                if state.unusedEnd >= 1.0 {
                    Circle()
                        .stroke(baseColor, lineWidth: lineWidth)
                } else {
                    if state.unusedEnd > 0 {
                        Circle()
                            .trim(from: 0, to: state.unusedEnd)
                            .stroke(baseColor, style: StrokeStyle(lineWidth: lineWidth, lineCap: .butt))
                            .rotationEffect(.degrees(-90))
                    }
                    ForEach(Array(state.segments.enumerated()), id: \.element.index) { offset, spec in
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
            }
            .animation(ZMotion.state(reduceMotion: reduceMotion), value: weekly)
            .padding(inset)
        } else {
            Circle()
                .stroke(Color.secondary.opacity(0.22), lineWidth: lineWidth)
                .padding(inset)
        }
    }

    @ViewBuilder
    private func ring(inset: CGFloat, lineWidth: CGFloat, percent: Double?) -> some View {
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
        }
        .padding(inset)
    }
}

/// Tightly paired vertical bar gauges when 1–3 providers report 5h/weekly quotas:
/// each provider renders a `[5h | weekly]` pair side-by-side.
struct QuotaBars: View {
    let quotas: [ProviderQuota]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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

    var body: some View {
        HStack(alignment: .bottom, spacing: 3.5) {
            if quotas.isEmpty {
                pairBars(session: nil, weekly: nil)
            } else {
                ForEach(Array(quotas.prefix(QuotaDisplaySettings.maxStatusBarProviders))) { quota in
                    pairBars(
                        session: quota.sessionRemainingPercent,
                        weekly: quota.weeklyRemainingPercent
                    )
                }
            }
        }
        .frame(height: Self.barHeight, alignment: .bottom)
    }

    private func pairBars(session: Double?, weekly: Double?) -> some View {
        HStack(alignment: .bottom, spacing: 1.5) {
            verticalBar(percent: session)
            verticalBar(percent: weekly)
        }
    }

    private func verticalBar(percent: Double?) -> some View {
        let filled = Self.fillHeight(percent: percent, totalHeight: Self.barHeight)
        return ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: 1.2)
                .fill(Color.secondary.opacity(percent != nil ? 0.35 : 0.20))
            RoundedRectangle(cornerRadius: 1.2)
                .fill(Color.primary)
                .frame(height: filled)
                .opacity(filled > 0 ? 1 : 0)
                .animation(ZMotion.micro(reduceMotion: reduceMotion), value: filled)
        }
        .frame(width: Self.barWidth, height: Self.barHeight, alignment: .bottom)
    }
}
