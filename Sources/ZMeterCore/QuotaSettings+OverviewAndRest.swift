import Foundation

/// Layout style for the All-Providers overview section in the menu bar popover.
public enum PopoverQuotaOverviewStyle: String, Codable, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case bars
    case rings

    public var id: String { rawValue }

    public func displayTitle(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .bars: L("Bars", chinese: chinese)
        case .rings: L("Rings", chinese: chinese)
        }
    }
}

/// Ordering strategy for quota providers in the All-Providers overview.
public enum QuotaProviderSortMode: String, Codable, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case defaultOrder
    case nextReset

    public var id: String { rawValue }

    public func displayTitle(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .defaultOrder: L("Default", chinese: chinese)
        case .nextReset: L("Next reset", chinese: chinese)
        }
    }
}

extension QuotaDisplaySettings {
    mutating func applyOverviewAndRest(
        enabled: Bool,
        style: PopoverQuotaOverviewStyle,
        sortMode: QuotaProviderSortMode,
        restKeys: [String]
    ) {
        popoverOverviewEnabled = enabled
        popoverOverviewStyle = style
        providerSortMode = sortMode
        restWhenEmptyProviderKeys = Self.sanitizeKeys(restKeys, limit: nil)
    }

    mutating func applyVisibilityKeys(
        hidden: [String],
        statusBar: [String],
        todayCard: [String]
    ) {
        let cleanedHidden = Self.sanitizeKeys(hidden, limit: nil)
        let hiddenSet = Set(cleanedHidden)
        hiddenProviderKeys = cleanedHidden
        statusBarProviderKeys = Self.sanitizeKeys(
            statusBar.filter { !hiddenSet.contains(QuotaParser.accountKey(for: $0)) },
            limit: Self.maxStatusBarProviders
        )
        todayCardProviderKeys = Self.sanitizeKeys(
            todayCard.filter { !hiddenSet.contains(QuotaParser.accountKey(for: $0)) },
            limit: nil
        )
    }

    mutating func applySpendCaps(
        daily: Double?,
        monthly: Double?,
        agentMonthly: [String: Double]
    ) {
        dailySpendCapUSD = SpendBudgetSanitizer.sanitizeCapUSD(daily)
        monthlySpendCapUSD = SpendBudgetSanitizer.sanitizeCapUSD(monthly)
        agentMonthlySpendCapsUSD = SpendBudgetSanitizer.sanitizeAgentCapsUSD(agentMonthly)
    }

    mutating func applyDecodedSpendCapsAndOverview(
        from container: KeyedDecodingContainer<CodingKeys>
    ) throws {
        dailySpendCapUSD = try SpendBudgetSanitizer.sanitizeCapUSD(
            container.decodeIfPresent(Double.self, forKey: .dailySpendCapUSD)
        )
        monthlySpendCapUSD = try SpendBudgetSanitizer.sanitizeCapUSD(
            container.decodeIfPresent(Double.self, forKey: .monthlySpendCapUSD)
        )
        agentMonthlySpendCapsUSD = try SpendBudgetSanitizer.sanitizeAgentCapsUSD(
            container.decodeIfPresent([String: Double].self, forKey: .agentMonthlySpendCapsUSD) ?? [:]
        )
        popoverOverviewEnabled = (try? container.decodeIfPresent(
            Bool.self,
            forKey: .popoverOverviewEnabled
        )) ?? false
        popoverOverviewStyle = (try? container.decodeIfPresent(
            PopoverQuotaOverviewStyle.self,
            forKey: .popoverOverviewStyle
        )) ?? .bars
        providerSortMode = (try? container.decodeIfPresent(
            QuotaProviderSortMode.self,
            forKey: .providerSortMode
        )) ?? .defaultOrder
        let rawRestKeys = (try? container.decodeIfPresent(
            [String].self,
            forKey: .restWhenEmptyProviderKeys
        )) ?? []
        restWhenEmptyProviderKeys = Self.sanitizeKeys(rawRestKeys, limit: nil)
    }

    static func compareByNextReset(
        _ lhs: ProviderQuota,
        _ rhs: ProviderQuota,
        hiddenMetricLabels: [String: [String]],
        now: Date
    ) -> Bool? {
        let lReset = earliestUpcomingResetDate(
            for: lhs,
            visibleMetrics: visibleMetrics(for: lhs, hiddenMetricLabels: hiddenMetricLabels),
            now: now
        )
        let rReset = earliestUpcomingResetDate(
            for: rhs,
            visibleMetrics: visibleMetrics(for: rhs, hiddenMetricLabels: hiddenMetricLabels),
            now: now
        )
        switch (lReset, rReset) {
        case let (lDate?, rDate?) where lDate != rDate:
            return lDate < rDate
        case (_?, nil):
            return true
        case (nil, _?):
            return false
        default:
            return nil
        }
    }

    func encodeOverviewAndRestSettings(to container: inout KeyedEncodingContainer<CodingKeys>) throws {
        if popoverOverviewEnabled {
            try container.encode(popoverOverviewEnabled, forKey: .popoverOverviewEnabled)
        }
        if popoverOverviewStyle != .bars {
            try container.encode(popoverOverviewStyle, forKey: .popoverOverviewStyle)
        }
        if providerSortMode != .defaultOrder {
            try container.encode(providerSortMode, forKey: .providerSortMode)
        }
        let cleanedRestKeys = Self.sanitizeKeys(restWhenEmptyProviderKeys, limit: nil)
        if !cleanedRestKeys.isEmpty {
            try container.encode(cleanedRestKeys, forKey: .restWhenEmptyProviderKeys)
        }
    }
}

public extension QuotaDisplaySettings {
    /// Returns the earliest upcoming reset date (`> now`) across the provider's visible metrics.
    static func earliestUpcomingResetDate(
        for quota: ProviderQuota,
        visibleMetrics: [QuotaMetricItem]? = nil,
        now: Date = Date()
    ) -> Date? {
        let metrics = visibleMetrics ?? quota.metrics
        let metricDates = metrics.compactMap(\.resetsAt).filter { $0 > now }
        if let earliest = metricDates.min() {
            return earliest
        }
        guard quota.metrics.isEmpty else { return nil }
        return [quota.sessionResetsAt, quota.weeklyResetsAt]
            .compactMap { $0 }
            .filter { $0 > now }
            .min()
    }

    /// Pure helper returning true when the provider is opted into Rest-when-empty and all of its
    /// visible percentage metrics are depleted (`0%` remaining). Providers with only spend or
    /// non-percentage metrics never enter the resting state.
    static func isProviderResting(
        _ quota: ProviderQuota,
        settings: QuotaDisplaySettings
    ) -> Bool {
        guard settings.isRestWhenEmptyEnabled(forProvider: quota.accountKey) else { return false }
        let visible = settings.visibleMetrics(for: quota)
        let percents = visible.compactMap { metric -> Double? in
            guard let pct = metric.remainingPercent, pct.isFinite else { return nil }
            return SafeNumerics.clampedPercent(pct)
        }
        guard !percents.isEmpty else { return false }
        return percents.allSatisfy { $0 <= 0 }
    }

    /// Convenience instance wrapper for `QuotaDisplaySettings.isProviderResting(_:settings:)`.
    func isProviderResting(_ quota: ProviderQuota) -> Bool {
        Self.isProviderResting(quota, settings: self)
    }

    /// Returns true if the given provider has at least one visible finite percentage metric
    /// and can therefore participate in Rest-when-empty dimming.
    func supportsRestWhenEmpty(for quota: ProviderQuota) -> Bool {
        visibleMetrics(for: quota).contains { metric in
            guard let pct = metric.remainingPercent else { return false }
            return pct.isFinite
        }
    }

    func isRestWhenEmptyEnabled(forProvider rawKey: String) -> Bool {
        let key = QuotaParser.accountKey(for: rawKey)
        return !key.isEmpty && restWhenEmptyProviderKeys.contains(key)
    }

    mutating func setPopoverOverviewEnabled(_ enabled: Bool) {
        popoverOverviewEnabled = enabled
    }

    mutating func setPopoverOverviewStyle(_ style: PopoverQuotaOverviewStyle) {
        popoverOverviewStyle = style
    }

    mutating func setProviderSortMode(_ mode: QuotaProviderSortMode) {
        providerSortMode = mode
    }

    mutating func setRestWhenEmpty(_ enabled: Bool, forProvider rawKey: String) {
        let key = QuotaParser.accountKey(for: rawKey)
        guard !key.isEmpty else { return }
        if enabled {
            if !restWhenEmptyProviderKeys.contains(key) {
                restWhenEmptyProviderKeys.append(key)
            }
        } else {
            restWhenEmptyProviderKeys.removeAll { $0 == key }
        }
    }

    mutating func toggleRestWhenEmpty(forProvider rawKey: String) {
        let key = QuotaParser.accountKey(for: rawKey)
        guard !key.isEmpty else { return }
        setRestWhenEmpty(!isRestWhenEmptyEnabled(forProvider: key), forProvider: key)
    }

    /// Resolves all non-hidden providers with at least one visible metric for the popover
    /// All-Providers overview, including menu bar providers.
    func resolvedAllOverviewQuotas(
        from detected: [ProviderQuota],
        context: QuotaDefaultContext = .empty,
        now: Date = Date()
    ) -> [ProviderQuota] {
        let hiddenSet = Set(hiddenProviderKeys)
        var unique: [ProviderQuota] = []
        var seen = Set<String>()
        for quota in detected {
            let key = quota.accountKey
            guard !hiddenSet.contains(key), !visibleMetrics(for: quota).isEmpty else { continue }
            if seen.insert(key).inserted {
                unique.append(quota)
            }
        }
        guard unique.count > 1 else { return unique }

        switch providerSortMode {
        case .nextReset:
            return Self.rankWindowQuotas(
                unique,
                context: context,
                sortMode: .nextReset,
                hiddenMetricLabels: hiddenMetricLabels,
                now: now
            )
        case .defaultOrder:
            guard hasCustomized else {
                return Self.rankWindowQuotas(unique, context: context)
            }
            let byKey = Dictionary(unique.map { ($0.accountKey, $0) }, uniquingKeysWith: { first, _ in first })
            var ordered: [ProviderQuota] = []
            var placed = Set<String>()
            for key in statusBarProviderKeys + todayCardProviderKeys {
                if let quota = byKey[key], placed.insert(key).inserted {
                    ordered.append(quota)
                }
            }
            let remaining = unique.filter { !placed.contains($0.accountKey) }
            if !remaining.isEmpty {
                ordered.append(contentsOf: Self.rankWindowQuotas(remaining, context: context))
            }
            return ordered
        }
    }
}
