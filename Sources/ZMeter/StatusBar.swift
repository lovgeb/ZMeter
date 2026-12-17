import SwiftUI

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

    func legend(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .rainbowRings: return StatusBarRingStyle.rainbowSegments.legend(chinese: chinese)
        case .progressiveRings: return StatusBarRingStyle.progressiveRainbow.legend(chinese: chinese)
        case .monochromeRings: return StatusBarRingStyle.monochrome.legend(chinese: chinese)
        case .bars: return L("Bars legend", chinese: chinese)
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

/// Menu bar item content: remaining 5h/weekly quota indicator on the left
/// (1–3 providers in concentric rings or tightly paired vertical health bars)
/// and today's token total on the right.
struct StatusBarView: View {
    @EnvironmentObject var store: Store

    var body: some View {
        let mode = StatusBarQuotaMode.resolve(
            from: store.quotas,
            settings: store.quotaSettings,
            context: store.quotaDefaultContext
        )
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
        .animation(nil, value: store.quotaSettings.providerStyles)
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
        accessibilityText(
            tokens: tokens,
            quotas: mode.displayedQuotas,
            quotaHealth: quotaHealth,
            lastSuccessfulQuotaFetch: lastSuccessfulQuotaFetch,
            now: now,
            chinese: chinese
        )
    }

    static func accessibilityText(
        tokens: String,
        quotas: [ProviderQuota],
        quotaHealth: QuotaHealthState = QuotaHealthState(),
        lastSuccessfulQuotaFetch: Date? = nil,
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
