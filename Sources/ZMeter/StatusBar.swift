import SwiftUI

enum StatusBarQuotaMode: Equatable {
    case rings([ProviderQuota])
    case bars([ProviderQuota])

    var displayedQuotas: [ProviderQuota] {
        switch self {
        case .rings(let list), .bars(let list):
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
            return .rings(selected)
        case .bars:
            return .bars(selected)
        }
    }
}

/// Reusable 1–3 provider gauge (concentric rings or tightly paired vertical
/// bars) shared by the menu bar item and the quota settings live preview.
struct StatusBarQuotaGauge: View {
    let mode: StatusBarQuotaMode

    var body: some View {
        switch mode {
        case .rings(let list):
            if list.isEmpty {
                QuotaRings(session: nil, weekly: nil)
                    .frame(width: 17, height: 17)
            } else if list.count == 1, let single = list.first {
                QuotaRings(
                    session: single.sessionRemainingPercent,
                    weekly: single.weeklyRemainingPercent
                )
                .frame(width: 17, height: 17)
            } else {
                HStack(alignment: .center, spacing: 2.5) {
                    ForEach(Array(list.prefix(QuotaDisplaySettings.maxStatusBarProviders))) { quota in
                        QuotaRings(
                            session: quota.sessionRemainingPercent,
                            weekly: quota.weeklyRemainingPercent,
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
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText(for: mode))
    }

    private func accessibilityText(for mode: StatusBarQuotaMode) -> String {
        let tokens = store.snapshot.map { Fmt.tokens($0.today.tokens) } ?? "—"
        var parts = [prefersChinese ? "ZMeter 今日 \(tokens) token" : "ZMeter today \(tokens) tokens"]
        for quota in mode.displayedQuotas {
            var qParts: [String] = []
            if let s = quota.sessionRemainingPercent {
                qParts.append(prefersChinese ? "5小时剩余 \(Int(s.rounded()))%" : "5h \(Int(s.rounded()))% remaining")
            }
            if let w = quota.weeklyRemainingPercent {
                qParts.append(prefersChinese ? "本周剩余 \(Int(w.rounded()))%" : "weekly \(Int(w.rounded()))% remaining")
            }
            if !qParts.isEmpty {
                parts.append("\(quota.provider) " + qParts.joined(separator: ", "))
            }
        }
        return parts.joined(separator: ", ")
    }
}

/// Concentric remaining-quota rings in the menu-bar battery's idiom:
/// black (label-color) fill arcs on gray tracks. Outer = 5h session,
/// inner = weekly; both show remaining fraction.
struct QuotaRings: View {
    let session: Double?
    let weekly: Double?
    var compact: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            ring(inset: 0.5, lineWidth: compact ? 1.5 : 1.6, percent: session)
            ring(inset: compact ? 3.1 : 3.2, lineWidth: compact ? 1.3 : 1.4, percent: weekly)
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
