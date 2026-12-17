import Foundation

/// User-configured background refresh cadence.
enum RefreshInterval: String, Codable, CaseIterable, Identifiable, Equatable {
    case auto
    case oneMinute
    case fiveMinutes
    case fifteenMinutes
    case thirtyMinutes
    case manual

    var id: String { rawValue }

    func displayTitle(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .auto: L("Auto", chinese: chinese)
        case .oneMinute: L("1 min", chinese: chinese)
        case .fiveMinutes: L("5 min", chinese: chinese)
        case .fifteenMinutes: L("15 min", chinese: chinese)
        case .thirtyMinutes: L("30 min", chinese: chinese)
        case .manual: L("Manual", chinese: chinese)
        }
    }
}

/// Visual presentation style for the 5h/weekly quota gauges in the macOS menu bar.
enum StatusBarQuotaStyle: String, Codable, CaseIterable, Identifiable, Equatable {
    case rings
    case bars

    var id: String { rawValue }
}

/// Visual style for the inner (weekly) ring in the dual-ring status bar gauge.
enum StatusBarRingStyle: String, Codable, CaseIterable, Identifiable, Equatable {
    case rainbowSegments
    case progressiveRainbow
    case monochrome

    var id: String { rawValue }
}

/// Complete visual presentation style for a single tracked provider in the menu bar.
enum StatusBarProviderStyle: String, Codable, CaseIterable, Identifiable, Equatable, Hashable {
    case rainbowRings
    case progressiveRings
    case monochromeRings
    case bars

    var id: String { rawValue }

    var quotaStyle: StatusBarQuotaStyle {
        switch self {
        case .rainbowRings, .progressiveRings, .monochromeRings: return .rings
        case .bars: return .bars
        }
    }

    var ringStyle: StatusBarRingStyle? {
        switch self {
        case .rainbowRings: return .rainbowSegments
        case .progressiveRings: return .progressiveRainbow
        case .monochromeRings: return .monochrome
        case .bars: return nil
        }
    }

    init(quotaStyle: StatusBarQuotaStyle, ringStyle: StatusBarRingStyle) {
        switch quotaStyle {
        case .bars:
            self = .bars
        case .rings:
            switch ringStyle {
            case .rainbowSegments: self = .rainbowRings
            case .progressiveRainbow: self = .progressiveRings
            case .monochrome: self = .monochromeRings
            }
        }
    }
}

/// Context used to rank default menu bar quota providers when the user
/// has not customized their selection (`hasCustomized == false`).
struct QuotaDefaultContext: Equatable {
    /// Canonical provider keys that have a configured subscription.
    let subscribedProviderKeys: Set<String>
    /// Recent period attributed token usage keyed by canonical provider key.
    let providerTokenUsage: [String: Int]

    static let empty = QuotaDefaultContext(subscribedProviderKeys: [], providerTokenUsage: [:])

    init(
        subscribedProviderKeys: Set<String> = [],
        providerTokenUsage: [String: Int] = [:]
    ) {
        self.subscribedProviderKeys = Set(
            subscribedProviderKeys
                .map { SubscriptionAttribution.canonicalKey(for: $0) }
                .filter { !$0.isEmpty }
        )
        var normalizedUsage: [String: Int] = [:]
        for (rawKey, tokens) in providerTokenUsage where tokens > 0 {
            let key = SubscriptionAttribution.canonicalKey(for: rawKey)
            guard !key.isEmpty else { continue }
            normalizedUsage[key, default: 0] += tokens
        }
        self.providerTokenUsage = normalizedUsage
    }
}

/// User-configured quota display preferences for both the macOS menu bar and
/// the Today card's supplementary quota section.
struct QuotaDisplaySettings: Codable, Equatable {
    static let maxStatusBarProviders = 3
    static let minStatusBarProviders = 1
    static let defaultActiveQuotaCount = 2
    static let thresholdPresets = [25, 15, 10]
    static let defaultLowThresholdPercent = 15

    var statusBarStyle: StatusBarQuotaStyle = .rings
    var ringStyle: StatusBarRingStyle = .rainbowSegments
    var providerStyles: [String: StatusBarProviderStyle] = [:]
    var statusBarProviderKeys: [String] = []
    var todayCardProviderKeys: [String] = []
    var hasCustomized: Bool = false
    var alertsEnabled: Bool = false
    var lowThresholdPercent: Int = QuotaDisplaySettings.defaultLowThresholdPercent
    var notifyOnReset: Bool = true
    var refreshInterval: RefreshInterval = .auto

    static let `default` = QuotaDisplaySettings()

    init(
        statusBarStyle: StatusBarQuotaStyle = .rings,
        ringStyle: StatusBarRingStyle = .rainbowSegments,
        providerStyles: [String: StatusBarProviderStyle] = [:],
        statusBarProviderKeys: [String] = [],
        todayCardProviderKeys: [String] = [],
        hasCustomized: Bool = false,
        alertsEnabled: Bool = false,
        lowThresholdPercent: Int = QuotaDisplaySettings.defaultLowThresholdPercent,
        notifyOnReset: Bool = true,
        refreshInterval: RefreshInterval = .auto
    ) {
        self.statusBarStyle = statusBarStyle
        self.ringStyle = ringStyle
        self.providerStyles = Self.sanitizeProviderStyles(providerStyles)
        self.statusBarProviderKeys = Self.sanitizeKeys(
            statusBarProviderKeys,
            limit: Self.maxStatusBarProviders
        )
        self.todayCardProviderKeys = Self.sanitizeKeys(todayCardProviderKeys, limit: nil)
        self.hasCustomized = hasCustomized
        self.alertsEnabled = alertsEnabled
        self.lowThresholdPercent = Self.sanitizeThreshold(lowThresholdPercent)
        self.notifyOnReset = notifyOnReset
        self.refreshInterval = refreshInterval
    }

    private enum CodingKeys: String, CodingKey {
        case statusBarStyle
        case ringStyle
        case providerStyles
        case statusBarProviderKeys
        case todayCardProviderKeys
        case hasCustomized
        case alertsEnabled
        case lowThresholdPercent
        case notifyOnReset
        case refreshInterval
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        statusBarStyle = try container.decodeIfPresent(StatusBarQuotaStyle.self, forKey: .statusBarStyle) ?? .rings
        ringStyle = try container.decodeIfPresent(StatusBarRingStyle.self, forKey: .ringStyle) ?? .rainbowSegments
        let rawStyles = try container.decodeIfPresent([String: StatusBarProviderStyle].self, forKey: .providerStyles) ?? [:]
        providerStyles = Self.sanitizeProviderStyles(rawStyles)
        let rawBar = try container.decodeIfPresent([String].self, forKey: .statusBarProviderKeys) ?? []
        let rawToday = try container.decodeIfPresent([String].self, forKey: .todayCardProviderKeys) ?? []
        statusBarProviderKeys = Self.sanitizeKeys(rawBar, limit: Self.maxStatusBarProviders)
        todayCardProviderKeys = Self.sanitizeKeys(rawToday, limit: nil)
        hasCustomized = try container.decodeIfPresent(Bool.self, forKey: .hasCustomized) ?? false
        alertsEnabled = try container.decodeIfPresent(Bool.self, forKey: .alertsEnabled) ?? false
        let rawThreshold = try container.decodeIfPresent(
            Int.self,
            forKey: .lowThresholdPercent
        ) ?? Self.defaultLowThresholdPercent
        lowThresholdPercent = Self.sanitizeThreshold(rawThreshold)
        notifyOnReset = try container.decodeIfPresent(Bool.self, forKey: .notifyOnReset) ?? true
        refreshInterval = try container.decodeIfPresent(
            RefreshInterval.self,
            forKey: .refreshInterval
        ) ?? .auto
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(statusBarStyle, forKey: .statusBarStyle)
        try container.encode(ringStyle, forKey: .ringStyle)
        try container.encode(Self.sanitizeProviderStyles(providerStyles), forKey: .providerStyles)
        try container.encode(Self.sanitizeKeys(statusBarProviderKeys, limit: Self.maxStatusBarProviders), forKey: .statusBarProviderKeys)
        try container.encode(Self.sanitizeKeys(todayCardProviderKeys, limit: nil), forKey: .todayCardProviderKeys)
        try container.encode(hasCustomized, forKey: .hasCustomized)
        try container.encode(alertsEnabled, forKey: .alertsEnabled)
        try container.encode(Self.sanitizeThreshold(lowThresholdPercent), forKey: .lowThresholdPercent)
        try container.encode(notifyOnReset, forKey: .notifyOnReset)
        try container.encode(refreshInterval, forKey: .refreshInterval)
    }

    var defaultProviderStyle: StatusBarProviderStyle {
        StatusBarProviderStyle(quotaStyle: statusBarStyle, ringStyle: ringStyle)
    }

    func customStyle(forProvider rawKey: String) -> StatusBarProviderStyle? {
        let key = QuotaParser.canonicalKey(for: rawKey)
        guard !key.isEmpty else { return nil }
        return providerStyles[key]
    }

    func resolvedStyle(forProvider rawKey: String) -> StatusBarProviderStyle {
        customStyle(forProvider: rawKey) ?? defaultProviderStyle
    }

    func hasCustomStyles(for keys: [String]) -> Bool {
        keys.contains { customStyle(forProvider: $0) != nil }
    }

    /// Resolves the ordered list (up to 3) of window-quota providers shown in the menu bar.
    /// When `hasCustomized == false`, prioritizes detected window-quota providers matching
    /// configured subscriptions, then highest recent period token usage, then alphabetical order.
    func resolvedStatusBarQuotas(
        from detected: [ProviderQuota],
        context: QuotaDefaultContext = .empty
    ) -> [ProviderQuota] {
        let windowDetected = detected.filter(\.hasWindowQuota)
        var uniqueWindow: [ProviderQuota] = []
        var byKey: [String: ProviderQuota] = [:]
        for quota in windowDetected where byKey[quota.canonicalKey] == nil {
            byKey[quota.canonicalKey] = quota
            uniqueWindow.append(quota)
        }

        if !hasCustomized {
            let ranked = uniqueWindow.sorted { lhs, rhs in
                let lSub = context.subscribedProviderKeys.contains(lhs.canonicalKey)
                let rSub = context.subscribedProviderKeys.contains(rhs.canonicalKey)
                if lSub != rSub { return lSub }

                let lTok = context.providerTokenUsage[lhs.canonicalKey] ?? 0
                let rTok = context.providerTokenUsage[rhs.canonicalKey] ?? 0
                if lTok != rTok { return lTok > rTok }

                return lhs.canonicalKey < rhs.canonicalKey
            }

            let matchedSubscribed = ranked.filter { context.subscribedProviderKeys.contains($0.canonicalKey) }
            if !matchedSubscribed.isEmpty {
                return Array(matchedSubscribed.prefix(Self.maxStatusBarProviders))
            }

            let activeUsed = ranked.filter { (context.providerTokenUsage[$0.canonicalKey] ?? 0) > 0 }
            if !activeUsed.isEmpty {
                return Array(activeUsed.prefix(Self.defaultActiveQuotaCount))
            }

            return Array(ranked.prefix(1))
        }

        return Array(
            statusBarProviderKeys
                .compactMap { byKey[$0] }
                .prefix(Self.maxStatusBarProviders)
        )
    }

    /// Resolves supplementary quotas for the Today card: opt-in only, and strictly
    /// excludes any provider currently shown in the menu bar.
    func resolvedTodayCardQuotas(
        from detected: [ProviderQuota],
        context: QuotaDefaultContext = .empty
    ) -> [ProviderQuota] {
        guard hasCustomized else { return [] }
        let statusBarKeys = Set(resolvedStatusBarQuotas(from: detected, context: context).map(\.canonicalKey))
        let byKey = Dictionary(
            detected.filter { !$0.metrics.isEmpty }.map { ($0.canonicalKey, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return todayCardProviderKeys.compactMap { key in
            guard !statusBarKeys.contains(key) else { return nil }
            return byKey[key]
        }
    }

    /// Combined active tracked quotas (menu bar + Today card) for tooltips.
    func activeTrackedQuotas(
        from detected: [ProviderQuota],
        context: QuotaDefaultContext = .empty
    ) -> [ProviderQuota] {
        resolvedStatusBarQuotas(from: detected, context: context)
            + resolvedTodayCardQuotas(from: detected, context: context)
    }

    mutating func materializeDefaultsIfNeeded(
        from detected: [ProviderQuota],
        context: QuotaDefaultContext = .empty
    ) {
        guard !hasCustomized else { return }
        statusBarProviderKeys = resolvedStatusBarQuotas(from: detected, context: context).map(\.canonicalKey)
        todayCardProviderKeys = []
        hasCustomized = true
    }

    mutating func setStyle(_ style: StatusBarQuotaStyle) {
        statusBarStyle = style
    }

    mutating func setRingStyle(_ style: StatusBarRingStyle) {
        ringStyle = style
    }

    mutating func setProviderStyle(_ style: StatusBarProviderStyle?, forProvider rawKey: String) {
        let key = QuotaParser.canonicalKey(for: rawKey)
        guard !key.isEmpty else { return }
        if let style {
            providerStyles[key] = style
        } else {
            providerStyles.removeValue(forKey: key)
        }
    }

    mutating func clearProviderStyles() {
        providerStyles.removeAll()
    }

    mutating func toggleStatusBarProvider(
        _ rawKey: String,
        detected: [ProviderQuota],
        context: QuotaDefaultContext = .empty
    ) {
        materializeDefaultsIfNeeded(from: detected, context: context)
        let key = QuotaParser.canonicalKey(for: rawKey)
        guard !key.isEmpty else { return }

        let activeWindowKeys = Set(detected.filter(\.hasWindowQuota).map(\.canonicalKey))

        if let index = statusBarProviderKeys.firstIndex(of: key) {
            var remaining = statusBarProviderKeys
            remaining.remove(at: index)
            // Keep at least 1 active provider when any window provider is available
            let activeBefore = statusBarProviderKeys.filter { activeWindowKeys.contains($0) }.count
            let activeAfter = remaining.filter { activeWindowKeys.contains($0) }.count
            if statusBarProviderKeys.count <= Self.minStatusBarProviders {
                return
            }
            if activeBefore > 0 && activeAfter == 0 {
                return
            }
            statusBarProviderKeys = remaining
        } else {
            guard statusBarProviderKeys.count < Self.maxStatusBarProviders else { return }
            statusBarProviderKeys.append(key)
        }
    }

    mutating func moveStatusBarProvider(
        _ rawKey: String,
        offset: Int,
        detected: [ProviderQuota],
        context: QuotaDefaultContext = .empty
    ) {
        materializeDefaultsIfNeeded(from: detected, context: context)
        let key = QuotaParser.canonicalKey(for: rawKey)
        guard let index = statusBarProviderKeys.firstIndex(of: key) else { return }
        let target = index + offset
        guard statusBarProviderKeys.indices.contains(target), target != index else { return }
        statusBarProviderKeys.swapAt(index, target)
    }

    mutating func toggleTodayCardProvider(
        _ rawKey: String,
        detected: [ProviderQuota],
        context: QuotaDefaultContext = .empty
    ) {
        materializeDefaultsIfNeeded(from: detected, context: context)
        let key = QuotaParser.canonicalKey(for: rawKey)
        guard !key.isEmpty else { return }
        let statusBarKeys = Set(resolvedStatusBarQuotas(from: detected, context: context).map(\.canonicalKey))
        guard !statusBarKeys.contains(key) else { return }

        if let index = todayCardProviderKeys.firstIndex(of: key) {
            todayCardProviderKeys.remove(at: index)
        } else {
            todayCardProviderKeys.append(key)
        }
    }

    mutating func setAlertsEnabled(_ enabled: Bool) {
        alertsEnabled = enabled
    }

    mutating func setLowThresholdPercent(_ percent: Int) {
        lowThresholdPercent = Self.sanitizeThreshold(percent)
    }

    mutating func setNotifyOnReset(_ enabled: Bool) {
        notifyOnReset = enabled
    }

    mutating func setRefreshInterval(_ interval: RefreshInterval) {
        refreshInterval = interval
    }

    var sanitized: QuotaDisplaySettings {
        QuotaDisplaySettings(
            statusBarStyle: statusBarStyle,
            ringStyle: ringStyle,
            providerStyles: providerStyles,
            statusBarProviderKeys: statusBarProviderKeys,
            todayCardProviderKeys: todayCardProviderKeys,
            hasCustomized: hasCustomized,
            alertsEnabled: alertsEnabled,
            lowThresholdPercent: lowThresholdPercent,
            notifyOnReset: notifyOnReset,
            refreshInterval: refreshInterval
        )
    }

    private static func sanitizeProviderStyles(
        _ raw: [String: StatusBarProviderStyle]
    ) -> [String: StatusBarProviderStyle] {
        var result: [String: StatusBarProviderStyle] = [:]
        let orderedKeys = raw.keys.sorted { lhs, rhs in
            let lhsCanonical = QuotaParser.canonicalKey(for: lhs) == lhs
            let rhsCanonical = QuotaParser.canonicalKey(for: rhs) == rhs
            if lhsCanonical != rhsCanonical {
                return lhsCanonical
            }
            return lhs < rhs
        }
        for rawKey in orderedKeys {
            let key = QuotaParser.canonicalKey(for: rawKey)
            guard !key.isEmpty, result[key] == nil else { continue }
            result[key] = raw[rawKey]
        }
        return result
    }

    static func sanitizeThreshold(_ value: Int) -> Int {
        thresholdPresets.contains(value) ? value : defaultLowThresholdPercent
    }

    private static func sanitizeKeys(_ raw: [String], limit: Int?) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for item in raw {
            let key = QuotaParser.canonicalKey(for: item)
            guard !key.isEmpty, seen.insert(key).inserted else { continue }
            result.append(key)
            if let limit, result.count >= limit { break }
        }
        return result
    }
}

enum QuotaDisplayPersistence {
    static let defaultsKey = "quotaDisplaySettings.v1"

    static func load(from defaults: UserDefaults = .standard) -> QuotaDisplaySettings {
        guard let data = defaults.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode(QuotaDisplaySettings.self, from: data) else {
            return .default
        }
        return decoded.sanitized
    }

    static func save(_ settings: QuotaDisplaySettings, to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(settings.sanitized) else { return }
        defaults.set(data, forKey: defaultsKey)
    }
}
