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
    var now: Date = Date()

    var body: some View {
        switch mode {
        case .rings(let list, let style):
            if list.isEmpty {
                QuotaRings(session: nil, weekly: nil, ringStyle: style, now: now)
                    .frame(width: 17, height: 17)
            } else if list.count == 1, let single = list.first {
                QuotaRings(
                    session: single.sessionRemainingPercent,
                    weekly: single.weeklyRemainingPercent,
                    ringStyle: style,
                    sessionResetsAt: single.sessionResetsAt,
                    sessionWindowDuration: single.sessionWindowDuration,
                    weeklyResetsAt: single.weeklyResetsAt,
                    weeklyWindowDuration: single.weeklyWindowDuration,
                    now: now
                )
                .frame(width: 17, height: 17)
            } else {
                HStack(alignment: .center, spacing: 2.5) {
                    ForEach(Array(list.prefix(QuotaDisplaySettings.maxStatusBarProviders))) { quota in
                        QuotaRings(
                            session: quota.sessionRemainingPercent,
                            weekly: quota.weeklyRemainingPercent,
                            ringStyle: style,
                            compact: true,
                            sessionResetsAt: quota.sessionResetsAt,
                            sessionWindowDuration: quota.sessionWindowDuration,
                            weeklyResetsAt: quota.weeklyResetsAt,
                            weeklyWindowDuration: quota.weeklyWindowDuration,
                            now: now
                        )
                        .frame(width: 16, height: 16)
                    }
                }
            }
        case .bars(let list):
            QuotaBars(quotas: list, now: now)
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
        HStack(alignment: .center, spacing: 5) {
            StatusBarQuotaGauge(mode: mode)
            Text(store.snapshot.map { Fmt.tokens($0.today.tokens) } ?? "—")
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .lineLimit(1)
                .fixedSize()
        }
        .padding(.horizontal, 4)
        .frame(maxHeight: .infinity, alignment: .center)
        .animation(nil, value: store.quotaSettings.statusBarStyle)
        .animation(nil, value: store.quotaSettings.ringStyle)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText(for: mode))
    }

    private func accessibilityText(for mode: StatusBarQuotaMode) -> String {
        let tokens = store.snapshot.map { Fmt.tokens($0.today.tokens) } ?? "—"
        return Self.accessibilityText(tokens: tokens, quotas: mode.displayedQuotas)
    }

    static func accessibilityText(
        tokens: String,
        quotas: [ProviderQuota],
        now: Date = Date(),
        chinese: Bool = prefersChinese
    ) -> String {
        var parts = [chinese ? "ZMeter 今日 \(tokens) token" : "ZMeter today \(tokens) tokens"]
        for quota in quotas {
            var qParts: [String] = []
            if let s = quota.sessionRemainingPercent {
                var text = chinese ? "5小时剩余 \(Int(s.rounded()))%" : "5h \(Int(s.rounded()))% remaining"
                if let pace = QuotaPaceCalculator.evaluateSession(for: quota, now: now),
                   let summary = QuotaPaceFormatter.summaryFragment(for: pace, chinese: chinese) {
                    text += chinese ? "（\(summary)）" : " (\(summary))"
                }
                qParts.append(text)
            }
            if let w = quota.weeklyRemainingPercent {
                var text = chinese ? "本周剩余 \(Int(w.rounded()))%" : "weekly \(Int(w.rounded()))% remaining"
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
        let sessionPace = QuotaPaceCalculator.evaluate(
            remainingPercent: session,
            resetsAt: sessionResetsAt,
            windowDuration: sessionWindowDuration,
            now: now
        )
        ZStack {
            ring(
                inset: 0.5,
                lineWidth: compact ? 1.5 : 1.6,
                percent: session,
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
                percent: weekly,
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

/// Tightly paired vertical bar gauges when 1–3 providers report 5h/weekly quotas:
/// each provider renders a `[5h | weekly]` pair side-by-side with optional elapsed-time ticks.
struct QuotaBars: View {
    let quotas: [ProviderQuota]
    var now: Date = Date()

    @Environment(\.colorScheme) private var colorScheme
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
                pairBars(session: nil, sessionPace: nil, weekly: nil, weeklyPace: nil)
            } else {
                ForEach(Array(quotas.prefix(QuotaDisplaySettings.maxStatusBarProviders))) { quota in
                    pairBars(
                        session: quota.sessionRemainingPercent,
                        sessionPace: QuotaPaceCalculator.evaluateSession(for: quota, now: now),
                        weekly: quota.weeklyRemainingPercent,
                        weeklyPace: QuotaPaceCalculator.evaluateWeekly(for: quota, now: now)
                    )
                }
            }
        }
        .frame(height: Self.barHeight, alignment: .bottom)
    }

    private func pairBars(
        session: Double?,
        sessionPace: QuotaPaceAssessment?,
        weekly: Double?,
        weeklyPace: QuotaPaceAssessment?
    ) -> some View {
        HStack(alignment: .bottom, spacing: 1.5) {
            verticalBar(percent: session, pace: sessionPace)
            verticalBar(percent: weekly, pace: weeklyPace)
        }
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
        let filled = Self.fillHeight(percent: percent, totalHeight: Self.barHeight)
        let tickOffset = Self.elapsedTickOffset(
            elapsedFraction: pace?.elapsedFraction,
            totalHeight: Self.barHeight
        )
        let tickColor = colorScheme == .dark ? Color.white : Color.black
        let tickShadow = colorScheme == .dark ? Color.black.opacity(0.65) : Color.white.opacity(0.85)
        return ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: 1.2)
                .fill(Color.secondary.opacity(percent != nil ? 0.35 : 0.20))
            RoundedRectangle(cornerRadius: 1.2)
                .fill(barFillColor(pace: pace))
                .frame(height: filled)
                .opacity(filled > 0 ? 1 : 0)
                .animation(ZMotion.micro(reduceMotion: reduceMotion), value: filled)
            if let tickOffset {
                Rectangle()
                    .fill(tickColor)
                    .frame(width: Self.barWidth + 1, height: 1)
                    .shadow(color: tickShadow, radius: 0.5, x: 0, y: 0)
                    .offset(y: -(tickOffset - 0.5))
            }
        }
        .frame(width: Self.barWidth, height: Self.barHeight, alignment: .bottom)
    }
}
