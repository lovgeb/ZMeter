import SwiftUI
import ZMeterCore
import ZMeterShared

extension StatusBarLayoutMode {
    var shortTitle: String {
        shortTitle(chinese: prefersChinese)
    }

    func shortTitle(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .mergedHorizontal: L("Layout merged", chinese: chinese)
        case .mergedStacked: L("Layout stacked", chinese: chinese)
        case .separateItems: L("Layout separate", chinese: chinese)
        }
    }
}

extension StatusBarContent {
    static func normalizeActiveIncidents(
        _ providerStatuses: [String: ProviderServiceStatus]
    ) -> [String: ProviderServiceStatus] {
        var activeIncidents: [String: ProviderServiceStatus] = [:]
        for (rawKey, status) in providerStatuses where status.isIncident {
            let key = QuotaParser.canonicalKey(for: rawKey)
            guard !key.isEmpty else { continue }
            activeIncidents[key] = ProviderServiceStatus(
                providerKey: key,
                severity: status.severity,
                incidentID: status.incidentID,
                summary: status.summary,
                checkedAt: .distantPast,
                statusPageURL: status.statusPageURL
            )
        }
        return activeIncidents
    }

    /// Returns the effective readout mode for an individual item in `.separateItems` layout.
    /// Global readouts (`.tokens`, `.spend`) attach only when `includeGlobalReadout` is `true`;
    /// per-provider readouts remain visible on every item.
    static func separateItemReadoutMode(
        for readoutMode: StatusBarReadoutMode,
        includeGlobalReadout: Bool
    ) -> StatusBarReadoutMode {
        if !includeGlobalReadout, readoutMode.isGlobalReadout {
            return .iconOnly
        }
        return readoutMode
    }

    /// Returns the effective token layout for an individual item in `.separateItems` layout.
    /// Global tokens (`.tokens`, `.spend`) attach only when `includeGlobalReadout` is `true`;
    /// per-provider tokens remain visible on every item.
    static func separateItemReadoutLayout(
        for layout: StatusBarReadoutLayout,
        includeGlobalReadout: Bool
    ) -> StatusBarReadoutLayout {
        includeGlobalReadout ? layout.sanitized : layout.omittingGlobalTokens()
    }

    /// Produces a single-provider `StatusBarContent` for an independent per-provider `NSStatusItem`.
    func sliced(
        for item: StatusBarQuotaItem,
        showMonogram: Bool = false,
        includeGlobalReadout: Bool = true
    ) -> StatusBarContent {
        let singleMode = StatusBarQuotaMode(
            items: [item],
            placeholderStyle: mode.placeholderStyle,
            quotaOrientation: mode.quotaOrientation,
            paceSchedule: mode.paceSchedule,
            limitingSelection: item.limitingWindow != nil ? mode.limitingSelection : nil
        )
        let scopedStatuses: [String: ProviderServiceStatus] = if let status = providerStatuses[
            item.quota.canonicalKey
        ] {
            [item.quota.canonicalKey: status]
        } else {
            [:]
        }
        let itemBaseLayout = StatusBarView.resolvedLayout(
            for: item,
            baseLayout: readoutLayout,
            providerLayouts: providerReadoutLayouts
        )
        let effectiveLayout = Self.separateItemReadoutLayout(
            for: itemBaseLayout,
            includeGlobalReadout: includeGlobalReadout
        )
        let effectiveReadoutMode = effectiveLayout.matchingReadoutMode
            ?? Self.separateItemReadoutMode(for: readoutMode, includeGlobalReadout: includeGlobalReadout)
        return StatusBarContent(
            mode: singleMode,
            layoutMode: .mergedHorizontal,
            showsMonogramForSingleItem: showMonogram,
            formattedTodayTokens: formattedTodayTokens,
            formattedSpendReadout: formattedSpendReadout,
            spendAccessibilitySummary: spendAccessibilitySummary,
            readoutMode: effectiveReadoutMode,
            readoutLayout: effectiveLayout,
            providerReadoutLayouts: [:],
            quotaOrientation: quotaOrientation,
            resetTimeDisplayStyle: resetTimeDisplayStyle,
            paceSchedule: paceSchedule,
            statusBarNow: paceReferenceDate,
            quotaHealth: quotaHealth,
            lastSuccessfulQuotaFetch: lastSuccessfulQuotaFetch,
            providerStatuses: scopedStatuses,
            allQuotas: allQuotas,
            hidePersonalInfo: hidePersonalInfo,
            highContrastStatusColors: highContrastStatusColors,
            statusColorOverrides: statusColorOverrides
        )
    }
}

extension StatusBarView {
    static func accessibilityText(
        tokens: String,
        mode: StatusBarQuotaMode,
        allQuotas: [ProviderQuota] = [],
        hidePersonalInfo: Bool = false,
        quotaOrientation: StatusBarQuotaOrientation = .remaining,
        paceSchedule: QuotaPaceSchedule? = nil,
        quotaHealth: QuotaHealthState = QuotaHealthState(),
        lastSuccessfulQuotaFetch: Date? = nil,
        providerStatuses: [String: ProviderServiceStatus] = [:],
        spendSummary: String? = nil,
        now: Date = Date(),
        chinese: Bool = prefersChinese
    ) -> String {
        accessibilityText(
            tokens: tokens,
            quotas: mode.displayedQuotas,
            allQuotas: allQuotas,
            hidePersonalInfo: hidePersonalInfo,
            limitingSelection: mode.limitingSelection,
            quotaOrientation: quotaOrientation,
            paceSchedule: paceSchedule ?? mode.paceSchedule,
            quotaHealth: quotaHealth,
            lastSuccessfulQuotaFetch: lastSuccessfulQuotaFetch,
            providerStatuses: providerStatuses,
            spendSummary: spendSummary,
            now: now,
            chinese: chinese
        )
    }

    static func accessibilityText(
        tokens: String,
        quotas: [ProviderQuota],
        allQuotas: [ProviderQuota] = [],
        hidePersonalInfo: Bool = false,
        limitingSelection: LimitingQuotaSelection? = nil,
        quotaOrientation: StatusBarQuotaOrientation = .remaining,
        paceSchedule: QuotaPaceSchedule = .default,
        quotaHealth: QuotaHealthState = QuotaHealthState(),
        lastSuccessfulQuotaFetch: Date? = nil,
        providerStatuses: [String: ProviderServiceStatus] = [:],
        spendSummary: String? = nil,
        now: Date = Date(),
        chinese: Bool = prefersChinese
    ) -> String {
        let resolvedAll = allQuotas.isEmpty ? quotas : allQuotas
        var parts = [chinese ? "ZMeter 今日 \(tokens) token" : "ZMeter today \(tokens) tokens"]
        if let spendSummary, !spendSummary.isEmpty { parts.append(spendSummary) }
        if let limitingSelection {
            let name = PersonalInfoRedaction.limitingProviderName(
                providerKey: limitingSelection.providerKey,
                fallbackName: limitingSelection.providerName,
                in: resolvedAll,
                hidePersonalInfo: hidePersonalInfo
            )
            parts.append(LimitingQuotaFormatter.accessibilityFragment(
                for: limitingSelection,
                providerNameOverride: name,
                chinese: chinese
            ))
        }
        let fragmentContext = AccessibilityFragmentContext(
            allQuotas: resolvedAll,
            hidePersonalInfo: hidePersonalInfo,
            quotaOrientation: quotaOrientation,
            paceSchedule: paceSchedule,
            now: now,
            chinese: chinese
        )
        for quota in quotas {
            if let fragment = quotaAccessibilityFragment(quota: quota, context: fragmentContext) {
                parts.append(fragment)
            }
        }
        if let healthPart = quotaHealthAccessibilityPart(
            quotaHealth: quotaHealth, lastSuccessfulQuotaFetch: lastSuccessfulQuotaFetch, now: now, chinese: chinese
        ) {
            parts.append(healthPart)
        }
        parts.append(contentsOf: ProviderServiceStatus.sortedIncidents(from: providerStatuses).map {
            $0.formattedIncident(style: .accessibility, chinese: chinese)
        })
        return parts.joined(separator: ", ")
    }

    private struct AccessibilityFragmentContext {
        let allQuotas: [ProviderQuota]
        let hidePersonalInfo: Bool
        let quotaOrientation: StatusBarQuotaOrientation
        let paceSchedule: QuotaPaceSchedule
        let now: Date
        let chinese: Bool
    }

    private static func quotaAccessibilityFragment(
        quota: ProviderQuota,
        context: AccessibilityFragmentContext
    ) -> String? {
        let qParts = [
            windowAccessibilityText(
                remainingPercent: quota.sessionRemainingPercent,
                label: (english: "5h", chinese: "5小时"),
                quotaOrientation: context.quotaOrientation,
                chinese: context.chinese
            ) {
                QuotaPaceCalculator.evaluateSession(for: quota, now: context.now, schedule: context.paceSchedule)
            },
            windowAccessibilityText(
                remainingPercent: quota.weeklyRemainingPercent,
                label: (english: "weekly", chinese: "本周"),
                quotaOrientation: context.quotaOrientation,
                chinese: context.chinese
            ) {
                QuotaPaceCalculator.evaluateWeekly(for: quota, now: context.now, schedule: context.paceSchedule)
            }
        ].compactMap { $0 }
        guard !qParts.isEmpty else { return nil }
        let title = quota.displayTitle(in: context.allQuotas, hidePersonalInfo: context.hidePersonalInfo)
        return "\(title) " + qParts.joined(separator: ", ")
    }

    /// Returns two per-provider compact readout strings when `mergedStacked` is active with
    /// exactly two providers and a per-provider readout mode or token layout.
    static func stackedRowReadouts(
        mode: StatusBarQuotaMode,
        layoutMode: StatusBarLayoutMode,
        readoutMode: StatusBarReadoutMode,
        quotaOrientation: StatusBarQuotaOrientation = .remaining,
        resetTimeDisplayStyle: ResetTimeDisplayStyle = .countdown,
        now: Date = Date(),
        calendar: Calendar = .current,
        locale: Locale? = nil,
        chinese: Bool = prefersChinese
    ) -> [String]? {
        let context = StatusBarTokenEvaluationContext(
            quotaOrientation: quotaOrientation,
            resetTimeDisplayStyle: resetTimeDisplayStyle,
            paceSchedule: mode.paceSchedule,
            now: now,
            calendar: calendar,
            locale: locale,
            chinese: chinese
        )
        return stackedRowReadouts(
            mode: mode,
            layoutMode: layoutMode,
            readoutLayout: StatusBarReadoutLayout.preset(for: readoutMode),
            context: context
        )
    }

    static func stackedRowReadouts(
        mode: StatusBarQuotaMode,
        layoutMode: StatusBarLayoutMode,
        readoutLayout: StatusBarReadoutLayout,
        providerReadoutLayouts: [String: StatusBarReadoutLayout] = [:],
        context: StatusBarTokenEvaluationContext
    ) -> [String]? {
        guard layoutMode.resolve(
            shownCount: mode.items.count,
            sourceMode: .pinned,
            readoutLayout: readoutLayout
        ).effectiveMode == .mergedStacked else { return nil }
        let resolvedLayouts = mode.items.map { item in
            resolvedLayout(for: item, baseLayout: readoutLayout, providerLayouts: providerReadoutLayouts)
        }
        guard resolvedLayouts.allSatisfy(\.isPerProviderStackedCompatible) else { return nil }
        return zip(mode.items, resolvedLayouts).map { item, itemLayout in
            evaluateLayout(itemLayout, item: item, context: context) ?? "—"
        }
    }

    @ViewBuilder
    func stackedRowsView(content: StatusBarContent, rows: [String]) -> some View {
        let gauge = StatusBarQuotaGauge(
            mode: content.mode,
            isStale: content.quotaHealth.isDegraded,
            showsStaleBadge: false,
            quotaOrientation: content.quotaOrientation,
            paceSchedule: content.paceSchedule,
            now: content.paceReferenceDate,
            providerSeverities: content.providerStatuses.mapValues(\.severity),
            layoutMode: .mergedStacked,
            statusColorPreferences: content.statusColorPreferences
        )
        VStack(alignment: .leading, spacing: 0.5) {
            ForEach(Array(zip(content.mode.items, rows).enumerated()), id: \.element.0.id) { _, pair in
                let rowLayout = Self.resolvedLayout(
                    for: pair.0,
                    baseLayout: content.readoutLayout,
                    providerLayouts: content.providerReadoutLayouts
                )
                HStack(alignment: .center, spacing: 3) {
                    if rowLayout.includesGauge {
                        gauge.stackedRowGauge(for: pair.0)
                    }
                    Text(pair.1)
                        .font(.system(size: 9, weight: .semibold).monospacedDigit())
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .fixedSize()
                }
                .frame(height: StatusBarQuotaGauge.stackedRowHeight, alignment: .center)
            }
        }
    }
}
