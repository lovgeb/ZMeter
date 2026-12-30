import Foundation

public struct StatusBarQuotaItem: Equatable, Identifiable, Sendable {
    public var id: String { quota.accountKey }
    public let quota: ProviderQuota
    public let style: StatusBarProviderStyle
    public let limitingWindow: QuotaWindowKind?

    public init(
        quota: ProviderQuota,
        style: StatusBarProviderStyle,
        limitingWindow: QuotaWindowKind? = nil
    ) {
        self.quota = quota
        self.style = style
        self.limitingWindow = limitingWindow
    }
}

public struct StatusBarQuotaMode: Equatable, Sendable {
    public let items: [StatusBarQuotaItem]
    public let placeholderStyle: StatusBarProviderStyle
    public let quotaOrientation: StatusBarQuotaOrientation
    public let paceSchedule: QuotaPaceSchedule
    public let limitingSelection: LimitingQuotaSelection?

    public init(
        items: [StatusBarQuotaItem],
        placeholderStyle: StatusBarProviderStyle = .rainbowRings,
        quotaOrientation: StatusBarQuotaOrientation = .remaining,
        paceSchedule: QuotaPaceSchedule = .default,
        limitingSelection: LimitingQuotaSelection? = nil
    ) {
        self.items = Array(items.prefix(QuotaDisplaySettings.maxStatusBarProviders))
        self.placeholderStyle = placeholderStyle
        self.quotaOrientation = quotaOrientation
        self.paceSchedule = paceSchedule.sanitized
        self.limitingSelection = limitingSelection
    }

    public var displayedQuotas: [ProviderQuota] {
        items.map(\.quota)
    }

    public var hasMixedStyles: Bool {
        Set(items.map(\.style)).count > 1
    }

    public var uniformStyle: StatusBarProviderStyle? {
        if items.isEmpty { return placeholderStyle }
        let styles = Set(items.map(\.style))
        return styles.count == 1 ? items[0].style : nil
    }

    public static func rings(
        _ quotas: [ProviderQuota],
        style: StatusBarRingStyle = .rainbowSegments,
        quotaOrientation: StatusBarQuotaOrientation = .remaining
    ) -> StatusBarQuotaMode {
        let itemStyle = StatusBarProviderStyle(quotaStyle: .rings, ringStyle: style)
        return StatusBarQuotaMode(
            items: quotas.prefix(QuotaDisplaySettings.maxStatusBarProviders).map {
                StatusBarQuotaItem(quota: $0, style: itemStyle)
            },
            placeholderStyle: itemStyle,
            quotaOrientation: quotaOrientation
        )
    }

    public static func bars(
        _ quotas: [ProviderQuota],
        monochrome: Bool = false,
        quotaOrientation: StatusBarQuotaOrientation = .remaining
    ) -> StatusBarQuotaMode {
        let style: StatusBarProviderStyle = monochrome ? .monochromeBars : .bars
        return StatusBarQuotaMode(
            items: quotas.prefix(QuotaDisplaySettings.maxStatusBarProviders).map {
                StatusBarQuotaItem(quota: $0, style: style)
            },
            placeholderStyle: style,
            quotaOrientation: quotaOrientation
        )
    }

    public static func resolve(
        from quotas: [ProviderQuota],
        settings: QuotaDisplaySettings = .default,
        context: QuotaDefaultContext = .empty,
        previousLimitingSelection: LimitingQuotaSelection? = nil,
        now: Date = Date()
    ) -> StatusBarQuotaMode {
        if settings.statusBarSourceMode == .autoLimiting {
            let selection = LimitingQuotaSelector.select(
                from: quotas,
                hiddenProviderKeys: settings.hiddenProviderKeys,
                previous: previousLimitingSelection,
                now: now,
                paceSchedule: settings.paceSchedule
            )
            let matched = selection.flatMap { sel in
                quotas.first(where: { $0.canonicalKey == sel.providerKey })
            }
            let items: [StatusBarQuotaItem] = if let selection, let matched {
                [
                    StatusBarQuotaItem(
                        quota: matched,
                        style: settings.resolvedStyle(forProvider: matched.canonicalKey),
                        limitingWindow: selection.window
                    )
                ]
            } else {
                []
            }
            return StatusBarQuotaMode(
                items: items,
                placeholderStyle: settings.defaultProviderStyle,
                quotaOrientation: settings.quotaOrientation,
                paceSchedule: settings.paceSchedule,
                limitingSelection: items.isEmpty ? nil : selection
            )
        }

        let selected = Array(
            settings.resolvedStatusBarQuotas(from: quotas, context: context)
                .prefix(QuotaDisplaySettings.maxStatusBarProviders)
        )
        let items = selected.map { quota in
            StatusBarQuotaItem(
                quota: quota,
                style: settings.resolvedStyle(forProvider: quota.accountKey)
            )
        }
        return StatusBarQuotaMode(
            items: items,
            placeholderStyle: settings.defaultProviderStyle,
            quotaOrientation: settings.quotaOrientation,
            paceSchedule: settings.paceSchedule
        )
    }
}

#if canImport(SwiftUI)
    import SwiftUI

    public enum SharedQuotaColors {
        public static func positive(for colorScheme: ColorScheme) -> Color {
            colorScheme == .dark
                ? Color.green.opacity(0.95)
                : Color(red: 0.08, green: 0.54, blue: 0.27)
        }

        public static func warning(for colorScheme: ColorScheme) -> Color {
            colorScheme == .dark
                ? Color.orange
                : Color(red: 0.78, green: 0.40, blue: 0.02)
        }

        public static func critical(for colorScheme: ColorScheme) -> Color {
            colorScheme == .dark
                ? Color(red: 1.0, green: 0.38, blue: 0.34)
                : Color(red: 0.80, green: 0.14, blue: 0.14)
        }

        public static func maintenance(for colorScheme: ColorScheme) -> Color {
            colorScheme == .dark
                ? Color(red: 0.38, green: 0.68, blue: 1.0)
                : Color(red: 0.12, green: 0.44, blue: 0.88)
        }

        public static func outageColor(
            for severity: ProviderServiceSeverity,
            colorScheme: ColorScheme
        ) -> Color {
            switch severity {
            case .operational:
                positive(for: colorScheme)
            case .maintenance:
                maintenance(for: colorScheme)
            case .degraded:
                warning(for: colorScheme)
            case .partialOutage:
                if colorScheme == .dark {
                    Color(red: 1.0, green: 0.48, blue: 0.18)
                } else {
                    Color(red: 0.84, green: 0.28, blue: 0.04)
                }
            case .majorOutage:
                critical(for: colorScheme)
            }
        }
    }

    public enum QuotaRingPalette {
        private struct RGBStop {
            let red: Double
            let green: Double
            let blue: Double
        }

        private static let darkStops: [RGBStop] = [
            RGBStop(red: 1.00, green: 0.27, blue: 0.27),
            RGBStop(red: 1.00, green: 0.60, blue: 0.10),
            RGBStop(red: 1.00, green: 0.87, blue: 0.12),
            RGBStop(red: 0.20, green: 0.86, blue: 0.42),
            RGBStop(red: 0.18, green: 0.82, blue: 0.96),
            RGBStop(red: 0.26, green: 0.54, blue: 1.00),
            RGBStop(red: 0.74, green: 0.38, blue: 1.00)
        ]

        private static let lightStops: [RGBStop] = [
            RGBStop(red: 0.90, green: 0.18, blue: 0.20),
            RGBStop(red: 0.94, green: 0.47, blue: 0.04),
            RGBStop(red: 0.86, green: 0.68, blue: 0.00),
            RGBStop(red: 0.10, green: 0.68, blue: 0.32),
            RGBStop(red: 0.00, green: 0.62, blue: 0.76),
            RGBStop(red: 0.13, green: 0.42, blue: 0.94),
            RGBStop(red: 0.58, green: 0.25, blue: 0.92)
        ]

        /// Seven ROYGBIV spectrum stops (index 0 = Red ... 6 = Violet),
        /// tuned for legibility on both Dark and Light appearances.
        public static func color(at index: Int, colorScheme: ColorScheme) -> Color {
            let clamped = ((index % 7) + 7) % 7
            let stop = (colorScheme == .dark ? darkStops : lightStops)[clamped]
            return Color(red: stop.red, green: stop.green, blue: stop.blue)
        }

        public static func dimmedOpacity(for colorScheme: ColorScheme) -> Double {
            colorScheme == .dark ? 0.24 : 0.20
        }
    }

    /// Reusable 1–3 provider gauge (concentric rings, vertical bars, or mixed
    /// per-provider styles) shared by the menu bar item, settings preview, and widgets.
    public struct StatusBarQuotaGauge: View {
        public let mode: StatusBarQuotaMode
        public var isStale: Bool
        public var showsStaleBadge: Bool
        public var quotaOrientation: StatusBarQuotaOrientation
        public var paceSchedule: QuotaPaceSchedule
        public var now: Date
        public var providerSeverities: [String: ProviderServiceSeverity]
        public var layoutMode: StatusBarLayoutMode
        public var showMonogramForSingleItem: Bool

        @Environment(\.colorScheme) private var colorScheme

        public init(
            mode: StatusBarQuotaMode,
            isStale: Bool = false,
            showsStaleBadge: Bool = true,
            quotaOrientation: StatusBarQuotaOrientation? = nil,
            paceSchedule: QuotaPaceSchedule? = nil,
            now: Date = Date(),
            providerSeverities: [String: ProviderServiceSeverity] = [:],
            layoutMode: StatusBarLayoutMode = .mergedHorizontal,
            showMonogramForSingleItem: Bool = false
        ) {
            self.mode = mode
            self.isStale = isStale
            self.showsStaleBadge = showsStaleBadge
            self.quotaOrientation = quotaOrientation ?? mode.quotaOrientation
            self.paceSchedule = (paceSchedule ?? mode.paceSchedule).sanitized
            self.now = now
            self.providerSeverities = providerSeverities
            self.layoutMode = layoutMode
            self.showMonogramForSingleItem = showMonogramForSingleItem
        }

        public static func interItemSpacing(
            from previous: StatusBarProviderStyle,
            to next: StatusBarProviderStyle
        ) -> CGFloat {
            if previous.quotaStyle == .rings, next.quotaStyle == .rings {
                return 3.5
            }
            return 3.5
        }

        public var body: some View {
            let overflowSummary = Self.unpinnedIncidentSummary(
                mode: mode,
                providerSeverities: providerSeverities
            )
            if let overflowSummary {
                HStack(alignment: .center, spacing: Self.overflowIndicatorSpacing) {
                    pinnedGaugesWithStaleDot
                    unpinnedOverflowBadge(for: overflowSummary, colorScheme: colorScheme)
                }
            } else {
                pinnedGaugesWithStaleDot
            }
        }

        private var pinnedGaugesWithStaleDot: some View {
            gaugeContent
                .overlay(alignment: .bottomTrailing) {
                    if isStale, showsStaleBadge {
                        Circle()
                            .fill(SharedQuotaColors.warning(for: colorScheme))
                            .frame(width: 5.5, height: 5.5)
                            .overlay {
                                Circle()
                                    .stroke(
                                        colorScheme == .dark ? Color.black.opacity(0.75) : Color.white.opacity(0.9),
                                        lineWidth: 1
                                    )
                            }
                            .offset(x: 1.5, y: 1.5)
                            .accessibilityLabel(L("Stale quota data"))
                    }
                }
        }

        @ViewBuilder
        private var gaugeContent: some View {
            let items = Array(mode.items.prefix(QuotaDisplaySettings.maxStatusBarProviders))
            if items.isEmpty {
                singleGauge(quota: nil, style: mode.placeholderStyle, compact: false, showMonogram: false)
            } else if items.count == 1, let single = items.first {
                singleGauge(
                    quota: single.quota,
                    style: single.style,
                    compact: false,
                    showMonogram: showMonogramForSingleItem
                )
            } else if layoutMode == .mergedStacked, items.count == 2 {
                stackedGaugeContent(items: items)
            } else {
                horizontalGaugeContent(items: items)
            }
        }

        @ViewBuilder
        func singleGauge(
            quota: ProviderQuota?,
            style: StatusBarProviderStyle,
            compact: Bool,
            showMonogram: Bool
        ) -> some View {
            let severity = Self.badgeSeverity(
                for: quota,
                mode: mode,
                providerSeverities: providerSeverities
            )
            singleGaugeBase(quota: quota, style: style, compact: compact, showMonogram: showMonogram)
                .opacity(Self.gaugeBaseOpacity(isStale: isStale, showsStaleBadge: showsStaleBadge))
                .overlay(alignment: .topTrailing) {
                    if let severity, severity.isIncident {
                        outageBadge(for: severity, colorScheme: colorScheme)
                    }
                }
        }

        @ViewBuilder
        private func singleGaugeBase(
            quota: ProviderQuota?,
            style: StatusBarProviderStyle,
            compact: Bool,
            showMonogram: Bool
        ) -> some View {
            let session = quota?.sessionRemainingPercent
            let weekly = quota?.weeklyRemainingPercent
            let monogram = showMonogram ? quota?.monogram : nil
            if let ringStyle = style.ringStyle {
                QuotaRings(
                    session: session,
                    weekly: weekly,
                    ringStyle: ringStyle,
                    compact: compact,
                    quotaOrientation: quotaOrientation,
                    sessionResetsAt: quota?.sessionResetsAt,
                    sessionWindowDuration: quota?.sessionWindowDuration,
                    weeklyResetsAt: quota?.weeklyResetsAt,
                    weeklyWindowDuration: quota?.weeklyWindowDuration,
                    now: now,
                    monogram: monogram,
                    paceSchedule: paceSchedule
                )
                .frame(width: compact ? 16 : 17, height: compact ? 16 : 17)
            } else {
                QuotaBarPair(
                    session: session,
                    sessionPace: quota.flatMap {
                        QuotaPaceCalculator.evaluateSession(for: $0, now: now, schedule: paceSchedule)
                    },
                    weekly: weekly,
                    weeklyPace: quota.flatMap {
                        QuotaPaceCalculator.evaluateWeekly(for: $0, now: now, schedule: paceSchedule)
                    },
                    quotaOrientation: quotaOrientation,
                    monochrome: style.isMonochromeBars,
                    monogram: monogram
                )
            }
        }
    }
#endif
