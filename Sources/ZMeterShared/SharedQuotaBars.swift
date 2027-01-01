import Foundation

#if canImport(SwiftUI)
    import SwiftUI

    public enum QuotaBarFillTone: Equatable, Sendable {
        case primary
        case positive
        case warning
        case critical
    }

    /// Single tightly paired vertical bar gauge (`[5h | weekly]`) for one provider.
    public struct QuotaBarPair: View {
        public let session: Double?
        public var sessionPace: QuotaPaceAssessment?
        public let weekly: Double?
        public var weeklyPace: QuotaPaceAssessment?
        public var quotaOrientation: StatusBarQuotaOrientation
        public var monochrome: Bool
        public var monogram: String?

        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.colorSchemeContrast) private var colorSchemeContrast
        @Environment(\.statusColorPreferences) private var statusColorPreferences
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        public init(
            session: Double?,
            sessionPace: QuotaPaceAssessment? = nil,
            weekly: Double?,
            weeklyPace: QuotaPaceAssessment? = nil,
            quotaOrientation: StatusBarQuotaOrientation = .remaining,
            monochrome: Bool = false,
            monogram: String? = nil
        ) {
            self.session = session
            self.sessionPace = sessionPace
            self.weekly = weekly
            self.weeklyPace = weeklyPace
            self.quotaOrientation = quotaOrientation
            self.monochrome = monochrome
            self.monogram = monogram
        }

        public static func fillTone(
            remainingPercent: Double?,
            pace: QuotaPaceAssessment?,
            monochrome: Bool
        ) -> QuotaBarFillTone {
            if monochrome { return .primary }
            if let pace, let tier = pace.tier {
                switch tier {
                case .runningHot:
                    return .critical
                case .onTrack:
                    if let ratio = pace.paceRatio, ratio > 1.0 {
                        return .warning
                    }
                    return .positive
                case .roomToSpare:
                    return .positive
                }
            }
            guard let remainingPercent, remainingPercent.isFinite else { return .primary }
            if remainingPercent < 15 { return .critical }
            if remainingPercent < 45 { return .warning }
            return .positive
        }

        public static let monogramWidth: CGFloat = 5.0
        public static let monogramSpacing: CGFloat = 1.0

        public var body: some View {
            HStack(alignment: .bottom, spacing: 0) {
                if let monogram, !monogram.isEmpty {
                    Text(monogram)
                        .font(.system(size: 6.5, weight: .bold, design: .rounded))
                        .foregroundStyle(.primary.opacity(0.88))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .frame(width: Self.monogramWidth, height: QuotaBars.barHeight, alignment: .center)
                        .padding(.trailing, Self.monogramSpacing)
                        .allowsHitTesting(false)
                }
                HStack(alignment: .bottom, spacing: 1.5) {
                    verticalBar(percent: session, pace: sessionPace)
                    verticalBar(percent: weekly, pace: weeklyPace)
                }
            }
            .frame(height: QuotaBars.barHeight, alignment: .bottom)
        }

        private func barFillColor(remainingPercent: Double?, pace: QuotaPaceAssessment?) -> Color {
            let highContrast = statusColorPreferences.effectiveHighContrast(for: colorSchemeContrast)
            let overrides = statusColorPreferences.overrides
            switch Self.fillTone(remainingPercent: remainingPercent, pace: pace, monochrome: monochrome) {
            case .primary:
                return Color.primary
            case .positive:
                return SharedQuotaColors.positive(
                    for: colorScheme,
                    highContrast: highContrast,
                    overrides: overrides
                )
            case .warning:
                return SharedQuotaColors.warning(
                    for: colorScheme,
                    highContrast: highContrast,
                    overrides: overrides
                )
            case .critical:
                return SharedQuotaColors.critical(
                    for: colorScheme,
                    highContrast: highContrast,
                    overrides: overrides
                )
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
                    .fill(barFillColor(remainingPercent: percent, pace: pace))
                    .frame(height: filled)
                    .opacity(filled > 0 ? 1 : 0)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: filled)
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

    /// Tightly paired vertical bar gauges when 1–3 providers report 5h/weekly quotas.
    public struct QuotaBars: View {
        public let quotas: [ProviderQuota]
        public var quotaOrientation: StatusBarQuotaOrientation
        public var monochrome: Bool
        public var now: Date
        public var paceSchedule: QuotaPaceSchedule?

        public static let barWidth: CGFloat = 3
        public static let barHeight: CGFloat = 15

        public init(
            quotas: [ProviderQuota],
            quotaOrientation: StatusBarQuotaOrientation = .remaining,
            monochrome: Bool = false,
            now: Date = Date(),
            paceSchedule: QuotaPaceSchedule? = nil
        ) {
            self.quotas = quotas
            self.quotaOrientation = quotaOrientation
            self.monochrome = monochrome
            self.now = now
            self.paceSchedule = paceSchedule
        }

        public static func fillHeight(
            percent: Double?,
            totalHeight: CGFloat = barHeight,
            minPositiveHeight: CGFloat = 2
        ) -> CGFloat {
            guard let percent, percent.isFinite, percent > 0, totalHeight > 0 else { return 0 }
            let clamped = min(max(percent, 0), 100)
            return min(totalHeight, max(minPositiveHeight, CGFloat(clamped / 100.0) * totalHeight))
        }

        /// Distance from the bottom of the vertical bar for the elapsed-time tick marker.
        public static func elapsedTickOffset(
            elapsedFraction: Double?,
            totalHeight: CGFloat = barHeight
        ) -> CGFloat? {
            guard let elapsedFraction, elapsedFraction.isFinite, totalHeight > 2,
                  elapsedFraction >= QuotaPaceCalculator.minElapsedFraction,
                  elapsedFraction <= 0.995 else { return nil }
            let raw = CGFloat(elapsedFraction) * totalHeight
            return min(max(1, raw), totalHeight - 1)
        }

        public var body: some View {
            HStack(alignment: .bottom, spacing: 3.5) {
                if quotas.isEmpty {
                    QuotaBarPair(
                        session: nil,
                        weekly: nil,
                        quotaOrientation: quotaOrientation,
                        monochrome: monochrome
                    )
                } else {
                    let displayed = Array(quotas.prefix(QuotaDisplaySettings.maxStatusBarProviders))
                    let showMonogram = displayed.count > 1
                    ForEach(displayed) { quota in
                        QuotaBarPair(
                            session: quota.sessionRemainingPercent,
                            sessionPace: QuotaPaceCalculator.evaluateSession(
                                for: quota,
                                now: now,
                                schedule: paceSchedule
                            ),
                            weekly: quota.weeklyRemainingPercent,
                            weeklyPace: QuotaPaceCalculator.evaluateWeekly(
                                for: quota,
                                now: now,
                                schedule: paceSchedule
                            ),
                            quotaOrientation: quotaOrientation,
                            monochrome: monochrome,
                            monogram: showMonogram ? quota.monogram : nil
                        )
                    }
                }
            }
            .frame(height: Self.barHeight, alignment: .bottom)
        }
    }
#endif
