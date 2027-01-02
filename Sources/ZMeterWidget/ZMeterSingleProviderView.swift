import Foundation
import SwiftUI
import WidgetKit
import ZMeterShared

struct ZMeterSingleProviderView: View {
    enum Layout {
        case medium
        case large

        var outerSpacing: CGFloat {
            switch self {
            case .medium:
                8
            case .large:
                12
            }
        }

        var heroStyle: ZMeterWidgetProviderHeroHeader.Style {
            switch self {
            case .medium:
                .medium
            case .large:
                .large
            }
        }

        var windowPairStyle: ZMeterWidgetQuotaWindowPair.Style {
            switch self {
            case .medium:
                .mediumSingleProvider
            case .large:
                .largeSingleProvider
            }
        }

        var insertsBottomSpacer: Bool {
            self == .large
        }

        var showsTokenBreakdown: Bool {
            self == .large
        }
    }

    let item: StatusBarQuotaItem
    var allQuotas: [ProviderQuota] = []
    var hidePersonalInfo: Bool = false
    var tokenTotals: WidgetTokenTotals?
    let isStale: Bool
    let orientation: StatusBarQuotaOrientation
    var resetTimeDisplayStyle: ResetTimeDisplayStyle = .countdown
    var paceSchedule: QuotaPaceSchedule = .default
    let now: Date
    let layout: Layout
    var showExtendedQuotaDetails: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: layout.outerSpacing) {
            ZMeterWidgetProviderHeroHeader(
                item: item,
                allQuotas: allQuotas,
                hidePersonalInfo: hidePersonalInfo,
                isStale: isStale,
                orientation: orientation,
                paceSchedule: paceSchedule,
                now: now,
                style: layout.heroStyle
            )

            ZMeterWidgetQuotaWindowPair(
                quota: item.quota,
                orientation: orientation,
                resetTimeDisplayStyle: resetTimeDisplayStyle,
                paceSchedule: paceSchedule,
                now: now,
                style: layout.windowPairStyle,
                showExtendedSummary: showExtendedQuotaDetails
            )

            if layout.insertsBottomSpacer {
                Spacer(minLength: 0)
            }

            if layout.showsTokenBreakdown, let tokenTotals {
                ZMeterWidgetTokenBreakdownStrip(totals: tokenTotals)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct ZMeterWidgetProviderHeroHeader: View {
    struct Style {
        let spacing: CGFloat
        let gaugeScale: CGFloat
        let gaugeFrameSize: CGFloat
        let titleSpacing: CGFloat
        let titleFontSize: CGFloat
        let titleWeight: Font.Weight
        let planFontSize: CGFloat
        let planWeight: Font.Weight
        let badgeFontSize: CGFloat
        let badgeHorizontalPadding: CGFloat
        let badgeVerticalPadding: CGFloat
        let horizontalPadding: CGFloat
        let verticalPadding: CGFloat

        static let large = Style(
            spacing: 12,
            gaugeScale: 2.8,
            gaugeFrameSize: 52,
            titleSpacing: 2,
            titleFontSize: 19,
            titleWeight: .bold,
            planFontSize: 12.5,
            planWeight: .medium,
            badgeFontSize: 11,
            badgeHorizontalPadding: 9,
            badgeVerticalPadding: 4,
            horizontalPadding: 0,
            verticalPadding: 2
        )

        static let medium = Style(
            spacing: 10,
            gaugeScale: 1.65,
            gaugeFrameSize: 32,
            titleSpacing: 1.5,
            titleFontSize: 14.5,
            titleWeight: .bold,
            planFontSize: 10.5,
            planWeight: .medium,
            badgeFontSize: 10,
            badgeHorizontalPadding: 8,
            badgeVerticalPadding: 3,
            horizontalPadding: 2,
            verticalPadding: 0
        )

        static func richCard(compact: Bool) -> Style {
            Style(
                spacing: 10,
                gaugeScale: compact ? 1.35 : 1.5,
                gaugeFrameSize: compact ? 26 : 30,
                titleSpacing: 1,
                titleFontSize: compact ? 13 : 14,
                titleWeight: .semibold,
                planFontSize: compact ? 10 : 10.5,
                planWeight: .regular,
                badgeFontSize: 9.5,
                badgeHorizontalPadding: 7,
                badgeVerticalPadding: 2.5,
                horizontalPadding: 0,
                verticalPadding: 0
            )
        }
    }

    let item: StatusBarQuotaItem
    var allQuotas: [ProviderQuota] = []
    var hidePersonalInfo: Bool = false
    let isStale: Bool
    let orientation: StatusBarQuotaOrientation
    var paceSchedule: QuotaPaceSchedule = .default
    let now: Date
    let style: Style

    var body: some View {
        let quota = item.quota
        let dominantTier = QuotaPaceCalculator.dominantTier(for: quota, now: now, schedule: paceSchedule)
        let quotasForTitle = allQuotas.isEmpty ? [quota] : allQuotas
        let displayTitle = PersonalInfoRedaction.displayTitle(
            for: quota,
            in: quotasForTitle,
            hidePersonalInfo: hidePersonalInfo
        )
        let visiblePlan = PersonalInfoRedaction.visiblePlan(
            for: quota,
            hidePersonalInfo: hidePersonalInfo
        ) ?? ""
        let compactPlan = SharedPlanFormatter.compactLabel(visiblePlan)

        HStack(alignment: .center, spacing: style.spacing) {
            ZMeterWidgetSingleProviderGauge(
                item: item,
                isStale: isStale,
                orientation: orientation,
                paceSchedule: paceSchedule,
                now: now,
                scale: style.gaugeScale,
                frameSize: style.gaugeFrameSize
            )

            VStack(alignment: .leading, spacing: style.titleSpacing) {
                Text(displayTitle)
                    .font(.system(size: style.titleFontSize, weight: style.titleWeight))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if !compactPlan.isEmpty {
                    Text(compactPlan)
                        .font(.system(size: style.planFontSize, weight: style.planWeight))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .layoutPriority(0)

            Spacer(minLength: 6)

            if let dominantTier {
                ZMeterWidgetPaceBadge(
                    tier: dominantTier,
                    fontSize: style.badgeFontSize,
                    horizontalPadding: style.badgeHorizontalPadding,
                    verticalPadding: style.badgeVerticalPadding
                )
                .layoutPriority(1)
            }
        }
        .padding(.horizontal, style.horizontalPadding)
        .padding(.vertical, style.verticalPadding)
    }
}
