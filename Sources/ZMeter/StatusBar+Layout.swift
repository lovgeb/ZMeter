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

    /// Produces a single-provider `StatusBarContent` for an independent per-provider `NSStatusItem`.
    func sliced(for item: StatusBarQuotaItem, showMonogram: Bool = false) -> StatusBarContent {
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
        return StatusBarContent(
            mode: singleMode,
            layoutMode: .mergedHorizontal,
            showsMonogramForSingleItem: showMonogram,
            formattedTodayTokens: formattedTodayTokens,
            formattedSpendReadout: formattedSpendReadout,
            spendAccessibilitySummary: spendAccessibilitySummary,
            readoutMode: readoutMode,
            quotaOrientation: quotaOrientation,
            resetTimeDisplayStyle: resetTimeDisplayStyle,
            paceSchedule: paceSchedule,
            statusBarNow: paceReferenceDate,
            quotaHealth: quotaHealth,
            lastSuccessfulQuotaFetch: lastSuccessfulQuotaFetch,
            providerStatuses: scopedStatuses
        )
    }
}

extension StatusBarState {
    @discardableResult
    func update(content next: StatusBarContent) -> Bool {
        guard next != content else { return false }
        content = next
        return true
    }
}

extension StatusBarView {
    /// Returns two per-provider compact readout strings when `mergedStacked` is active with
    /// exactly two providers and a per-provider readout mode (`.percent`, `.resetCountdown`,
    /// `.percentAndReset`). Returns `nil` for 0/1/3 providers or global/icon-only readouts.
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
        guard layoutMode == .mergedStacked, mode.items.count == 2 else { return nil }
        switch readoutMode {
        case .iconOnly, .tokens, .spend:
            return nil
        case .percent, .resetCountdown, .percentAndReset:
            return mode.items.map { item in
                singleItemReadout(
                    item: item,
                    readoutMode: readoutMode,
                    quotaOrientation: quotaOrientation,
                    resetTimeDisplayStyle: resetTimeDisplayStyle,
                    now: now,
                    calendar: calendar,
                    locale: locale,
                    chinese: chinese
                )
            }
        }
    }

    private static func singleItemReadout(
        item: StatusBarQuotaItem,
        readoutMode: StatusBarReadoutMode,
        quotaOrientation: StatusBarQuotaOrientation = .remaining,
        resetTimeDisplayStyle: ResetTimeDisplayStyle = .countdown,
        now: Date = Date(),
        calendar: Calendar = .current,
        locale: Locale? = nil,
        chinese: Bool = prefersChinese
    ) -> String {
        switch readoutMode {
        case .percent:
            return primaryPercentText(for: item, quotaOrientation: quotaOrientation) ?? "—"
        case .resetCountdown:
            return primaryResetText(
                for: item,
                style: resetTimeDisplayStyle,
                now: now,
                calendar: calendar,
                locale: locale,
                chinese: chinese
            ) ?? "—"
        case .percentAndReset:
            let pct = primaryPercentText(for: item, quotaOrientation: quotaOrientation)
            let reset = primaryResetText(
                for: item,
                style: resetTimeDisplayStyle,
                now: now,
                calendar: calendar,
                locale: locale,
                chinese: chinese
            )
            switch (pct, reset) {
            case let (pct?, reset?):
                return "\(pct) · \(reset)"
            case let (pct?, nil):
                return pct
            case let (nil, reset?):
                return reset
            case (nil, nil):
                return "—"
            }
        case .iconOnly, .tokens, .spend:
            return "—"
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
            layoutMode: .mergedStacked
        )
        VStack(alignment: .leading, spacing: 0.5) {
            ForEach(Array(zip(content.mode.items, rows).enumerated()), id: \.element.0.id) { _, pair in
                HStack(alignment: .center, spacing: 3) {
                    gauge.stackedRowGauge(for: pair.0)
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
