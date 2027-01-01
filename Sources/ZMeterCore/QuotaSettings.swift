import Foundation

/// User-configured background refresh cadence.
public enum RefreshInterval: String, Codable, CaseIterable, Identifiable, Equatable, Sendable {
    case auto
    case oneMinute
    case fiveMinutes
    case fifteenMinutes
    case thirtyMinutes
    case manual

    public var id: String { rawValue }

    /// Whether automatic/background triggers (timers, wake, day change, popover open) may run refreshes.
    public var allowsAutomaticRefresh: Bool {
        self != .manual
    }

    /// Effective cache TTL for quota network fetches derived from this refresh cadence.
    public var quotaCacheTTL: TimeInterval {
        switch self {
        case .oneMinute:
            60
        case .auto, .fiveMinutes, .fifteenMinutes, .thirtyMinutes, .manual:
            300
        }
    }

    /// Effective cache TTL for hourly activity and per-client breakdown fetches derived from this refresh cadence.
    public var hourlyCacheTTL: TimeInterval {
        switch self {
        case .oneMinute:
            60
        case .auto, .fiveMinutes, .fifteenMinutes, .thirtyMinutes, .manual:
            120
        }
    }

    public func displayTitle(chinese: Bool = prefersChinese) -> String {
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

/// User-configured macOS Keep Awake mode.
public enum KeepAwakeMode: String, Codable, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case off
    case automatic
    case manual

    public var id: String { rawValue }

    public func displayTitle(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .off: L("Off", chinese: chinese)
        case .automatic: L("Automatic", chinese: chinese)
        case .manual: L("Manual", chinese: chinese)
        }
    }
}

/// Visual presentation style for the 5h/weekly quota gauges in the macOS menu bar.
public enum StatusBarQuotaStyle: String, Codable, CaseIterable, Identifiable, Equatable, Sendable {
    case rings
    case bars

    public var id: String { rawValue }
}

/// Visual style for the inner (weekly) ring in the dual-ring status bar gauge.
public enum StatusBarRingStyle: String, Codable, CaseIterable, Identifiable, Equatable, Sendable {
    case rainbowSegments
    case progressiveRainbow
    case monochrome

    public var id: String { rawValue }
}

/// Single-line readout rendered beside the menu bar quota gauge.
public enum StatusBarReadoutMode: String, Codable, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case tokens
    case percent
    case resetCountdown
    case percentAndReset
    case spend
    case iconOnly

    public var id: String { rawValue }

    public var showsResetCountdown: Bool {
        self == .resetCountdown || self == .percentAndReset
    }
}

/// Whether quota gauges and percentage labels display remaining or used quota.
public enum StatusBarQuotaOrientation: String, Codable, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case remaining
    case used

    public var id: String { rawValue }

    /// Converts a remaining percentage (0...100) into the displayed percentage
    /// for this orientation, clamped to 0...100.
    public func displayedPercent(fromRemaining remainingPercent: Double?) -> Double? {
        guard let remainingPercent, remainingPercent.isFinite else { return nil }
        let clamped = min(max(remainingPercent, 0), 100)
        switch self {
        case .remaining:
            return clamped
        case .used:
            return 100.0 - clamped
        }
    }
}

/// Complete visual presentation style for a single tracked provider in the menu bar.
public enum StatusBarProviderStyle: String, Codable, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case rainbowRings
    case progressiveRings
    case monochromeRings
    case bars
    case monochromeBars

    public var id: String { rawValue }

    public var quotaStyle: StatusBarQuotaStyle {
        switch self {
        case .rainbowRings, .progressiveRings, .monochromeRings: .rings
        case .bars, .monochromeBars: .bars
        }
    }

    public var ringStyle: StatusBarRingStyle? {
        switch self {
        case .rainbowRings: .rainbowSegments
        case .progressiveRings: .progressiveRainbow
        case .monochromeRings: .monochrome
        case .bars, .monochromeBars: nil
        }
    }

    public var isMonochromeBars: Bool {
        self == .monochromeBars
    }

    public init(quotaStyle: StatusBarQuotaStyle, ringStyle: StatusBarRingStyle) {
        switch quotaStyle {
        case .bars:
            self = ringStyle == .monochrome ? .monochromeBars : .bars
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
public struct QuotaDefaultContext: Equatable, Sendable {
    /// Canonical provider keys that have a configured subscription.
    public let subscribedProviderKeys: Set<String>
    /// Recent period attributed token usage keyed by canonical provider key.
    public let providerTokenUsage: [String: Int]

    public static let empty = QuotaDefaultContext(subscribedProviderKeys: [], providerTokenUsage: [:])

    public init(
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
            normalizedUsage[key] = (normalizedUsage[key] ?? 0).addingSaturating(tokens)
        }
        self.providerTokenUsage = normalizedUsage
    }
}

/// User-configured quota display preferences for both the macOS menu bar and
/// the Today card's supplementary quota section.
public struct QuotaDisplaySettings: Codable, Equatable, Sendable {
    public static let maxStatusBarProviders = 3
    public static let minStatusBarProviders = 1
    public static let defaultActiveQuotaCount = 2
    public static let keepAwakeCooldownPresets = [5, 15, 30]
    public static let defaultKeepAwakeCooldownMinutes = 15
    public static let defaultLocalAPIPort = 19849
    public static let minLocalAPIPort = 1024
    public static let maxLocalAPIPort = 65535

    public var statusBarSourceMode: StatusBarQuotaSourceMode = .pinned
    public var statusBarLayoutMode: StatusBarLayoutMode = .mergedHorizontal
    public var statusBarStyle: StatusBarQuotaStyle = .rings
    public var ringStyle: StatusBarRingStyle = .rainbowSegments
    public var readoutMode: StatusBarReadoutMode = .tokens
    public var quotaOrientation: StatusBarQuotaOrientation = .remaining
    public var resetTimeDisplayStyle: ResetTimeDisplayStyle = .countdown
    public var providerStyles: [String: StatusBarProviderStyle] = [:]
    public var statusBarProviderKeys: [String] = []
    public var todayCardProviderKeys: [String] = []
    public var hiddenProviderKeys: [String] = []
    public var hiddenMetricLabels: [String: [String]] = [:]
    public var hasCustomized: Bool = false
    public var appLanguage: AppLanguagePreference = .system
    public var refreshInterval: RefreshInterval = .auto
    public var keepAwakeMode: KeepAwakeMode = .off
    public var keepAwakeCooldownMinutes: Int = QuotaDisplaySettings.defaultKeepAwakeCooldownMinutes
    public var keepAwakePreventDisplaySleep: Bool = false
    public var globalHotkey: GlobalHotkey? = .defaultToggle
    public var providerStatusChecksEnabled: Bool = true
    public var paceSchedule: QuotaPaceSchedule = .default
    public var localAPIEnabled: Bool = false
    public var localAPIPort: Int = QuotaDisplaySettings.defaultLocalAPIPort
    public var addedProviderKeys: [String] = []
    public var customProviders: [CustomProviderEntry] = []
    public var dailySpendCapUSD: Double?
    public var monthlySpendCapUSD: Double?
    public var agentMonthlySpendCapsUSD: [String: Double] = [:]
    public var preferredCurrency: PreferredCurrency = .auto
    public var localRuntimeSettings: LocalRuntimeSettings = .default
    public var hidePersonalInfo: Bool = false
    public var disableKeychainAccess: Bool = false

    public static let `default` = QuotaDisplaySettings()

    public init(
        statusBarSourceMode: StatusBarQuotaSourceMode = .pinned,
        statusBarLayoutMode: StatusBarLayoutMode = .mergedHorizontal,
        statusBarStyle: StatusBarQuotaStyle = .rings,
        ringStyle: StatusBarRingStyle = .rainbowSegments,
        readoutMode: StatusBarReadoutMode = .tokens,
        quotaOrientation: StatusBarQuotaOrientation = .remaining,
        resetTimeDisplayStyle: ResetTimeDisplayStyle = .countdown,
        providerStyles: [String: StatusBarProviderStyle] = [:],
        statusBarProviderKeys: [String] = [],
        todayCardProviderKeys: [String] = [],
        hiddenProviderKeys: [String] = [],
        hiddenMetricLabels: [String: [String]] = [:],
        hasCustomized: Bool = false,
        appLanguage: AppLanguagePreference = .system,
        refreshInterval: RefreshInterval = .auto,
        keepAwakeMode: KeepAwakeMode = .off,
        keepAwakeCooldownMinutes: Int = QuotaDisplaySettings.defaultKeepAwakeCooldownMinutes,
        keepAwakePreventDisplaySleep: Bool = false,
        globalHotkey: GlobalHotkey? = .defaultToggle,
        providerStatusChecksEnabled: Bool = true,
        paceSchedule: QuotaPaceSchedule = .default,
        localAPIEnabled: Bool = false,
        localAPIPort: Int = QuotaDisplaySettings.defaultLocalAPIPort,
        addedProviderKeys: [String] = [],
        customProviders: [CustomProviderEntry] = [],
        dailySpendCapUSD: Double? = nil,
        monthlySpendCapUSD: Double? = nil,
        agentMonthlySpendCapsUSD: [String: Double] = [:],
        preferredCurrency: PreferredCurrency = .auto,
        localRuntimeSettings: LocalRuntimeSettings = .default,
        hidePersonalInfo: Bool = false,
        disableKeychainAccess: Bool = false
    ) {
        self.statusBarSourceMode = statusBarSourceMode
        self.statusBarLayoutMode = statusBarLayoutMode
        self.statusBarStyle = statusBarStyle
        self.ringStyle = ringStyle
        self.readoutMode = readoutMode
        self.quotaOrientation = quotaOrientation
        self.resetTimeDisplayStyle = resetTimeDisplayStyle
        self.providerStyles = Self.sanitizeProviderStyles(providerStyles)
        let cleanedHidden = Self.sanitizeKeys(hiddenProviderKeys, limit: nil)
        let hiddenSet = Set(cleanedHidden)
        self.hiddenProviderKeys = cleanedHidden
        self.hiddenMetricLabels = Self.sanitizeHiddenMetricLabels(hiddenMetricLabels)
        self.statusBarProviderKeys = Self.sanitizeKeys(
            statusBarProviderKeys.filter { !hiddenSet.contains(QuotaParser.accountKey(for: $0)) },
            limit: Self.maxStatusBarProviders
        )
        self.todayCardProviderKeys = Self.sanitizeKeys(
            todayCardProviderKeys.filter { !hiddenSet.contains(QuotaParser.accountKey(for: $0)) },
            limit: nil
        )
        self.hasCustomized = hasCustomized
        self.appLanguage = appLanguage
        self.refreshInterval = refreshInterval
        self.keepAwakeMode = keepAwakeMode
        self.keepAwakeCooldownMinutes = Self.sanitizeKeepAwakeCooldown(keepAwakeCooldownMinutes)
        self.keepAwakePreventDisplaySleep = keepAwakePreventDisplaySleep
        self.globalHotkey = globalHotkey?.sanitized
        self.providerStatusChecksEnabled = providerStatusChecksEnabled
        self.paceSchedule = paceSchedule.sanitized
        self.localAPIEnabled = localAPIEnabled
        self.localAPIPort = Self.sanitizeLocalAPIPort(localAPIPort)
        self.addedProviderKeys = Self.sanitizeProviderKeys(addedProviderKeys)
        self.customProviders = Self.sanitizeCustomProviders(customProviders)
        self.dailySpendCapUSD = SpendBudgetSanitizer.sanitizeCapUSD(dailySpendCapUSD)
        self.monthlySpendCapUSD = SpendBudgetSanitizer.sanitizeCapUSD(monthlySpendCapUSD)
        self.agentMonthlySpendCapsUSD = SpendBudgetSanitizer.sanitizeAgentCapsUSD(agentMonthlySpendCapsUSD)
        self.preferredCurrency = preferredCurrency
        self.localRuntimeSettings = localRuntimeSettings.sanitized
        self.hidePersonalInfo = hidePersonalInfo
        self.disableKeychainAccess = disableKeychainAccess
    }

    private enum CodingKeys: String, CodingKey {
        case statusBarSourceMode
        case statusBarLayoutMode
        case statusBarStyle
        case ringStyle
        case readoutMode
        case quotaOrientation
        case resetTimeDisplayStyle
        case providerStyles
        case statusBarProviderKeys
        case todayCardProviderKeys
        case hiddenProviderKeys
        case hiddenMetricLabels
        case hasCustomized
        case appLanguage
        case refreshInterval
        case keepAwakeMode
        case keepAwakeCooldownMinutes
        case keepAwakePreventDisplaySleep
        case globalHotkey
        case providerStatusChecksEnabled
        case paceSchedule
        case localAPIEnabled
        case localAPIPort
        case addedProviderKeys
        case customProviders
        case dailySpendCapUSD
        case monthlySpendCapUSD
        case agentMonthlySpendCapsUSD
        case preferredCurrency
        case localRuntimeSettings
        case hidePersonalInfo
        case disableKeychainAccess
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        statusBarSourceMode = try container.decodeIfPresent(
            StatusBarQuotaSourceMode.self,
            forKey: .statusBarSourceMode
        ) ?? .pinned
        statusBarLayoutMode = try container.decodeIfPresent(StatusBarLayoutMode.self, forKey: .statusBarLayoutMode)
            ?? .mergedHorizontal
        statusBarStyle = try container.decodeIfPresent(StatusBarQuotaStyle.self, forKey: .statusBarStyle) ?? .rings
        ringStyle = try container.decodeIfPresent(StatusBarRingStyle.self, forKey: .ringStyle) ?? .rainbowSegments
        readoutMode = try container.decodeIfPresent(StatusBarReadoutMode.self, forKey: .readoutMode) ?? .tokens
        quotaOrientation = try container.decodeIfPresent(
            StatusBarQuotaOrientation.self,
            forKey: .quotaOrientation
        ) ?? .remaining
        resetTimeDisplayStyle = try container.decodeIfPresent(
            ResetTimeDisplayStyle.self,
            forKey: .resetTimeDisplayStyle
        ) ?? .countdown
        let rawStyles = try container
            .decodeIfPresent([String: StatusBarProviderStyle].self, forKey: .providerStyles) ?? [:]
        providerStyles = Self.sanitizeProviderStyles(rawStyles)
        let rawHidden = try container.decodeIfPresent([String].self, forKey: .hiddenProviderKeys) ?? []
        let cleanedHidden = Self.sanitizeKeys(rawHidden, limit: nil)
        let hiddenSet = Set(cleanedHidden)
        hiddenProviderKeys = cleanedHidden
        let rawHiddenMetrics = try container
            .decodeIfPresent([String: [String]].self, forKey: .hiddenMetricLabels) ?? [:]
        hiddenMetricLabels = Self.sanitizeHiddenMetricLabels(rawHiddenMetrics)
        let rawBar = try container.decodeIfPresent([String].self, forKey: .statusBarProviderKeys) ?? []
        let rawToday = try container.decodeIfPresent([String].self, forKey: .todayCardProviderKeys) ?? []
        statusBarProviderKeys = Self.sanitizeKeys(
            rawBar.filter { !hiddenSet.contains(QuotaParser.accountKey(for: $0)) },
            limit: Self.maxStatusBarProviders
        )
        todayCardProviderKeys = Self.sanitizeKeys(
            rawToday.filter { !hiddenSet.contains(QuotaParser.accountKey(for: $0)) },
            limit: nil
        )
        hasCustomized = try container.decodeIfPresent(Bool.self, forKey: .hasCustomized) ?? false
        appLanguage = try container.decodeIfPresent(AppLanguagePreference.self, forKey: .appLanguage) ?? .system
        refreshInterval = try container.decodeIfPresent(
            RefreshInterval.self,
            forKey: .refreshInterval
        ) ?? .auto
        keepAwakeMode = try container.decodeIfPresent(
            KeepAwakeMode.self,
            forKey: .keepAwakeMode
        ) ?? .off
        let rawCooldown = try container.decodeIfPresent(
            Int.self,
            forKey: .keepAwakeCooldownMinutes
        ) ?? Self.defaultKeepAwakeCooldownMinutes
        keepAwakeCooldownMinutes = Self.sanitizeKeepAwakeCooldown(rawCooldown)
        keepAwakePreventDisplaySleep = try container.decodeIfPresent(
            Bool.self,
            forKey: .keepAwakePreventDisplaySleep
        ) ?? false
        if container.contains(.globalHotkey) {
            globalHotkey = try container.decodeIfPresent(GlobalHotkey.self, forKey: .globalHotkey)?.sanitized
        } else {
            globalHotkey = .defaultToggle
        }
        providerStatusChecksEnabled = try container.decodeIfPresent(
            Bool.self,
            forKey: .providerStatusChecksEnabled
        ) ?? true
        paceSchedule = try container.decodeIfPresent(
            QuotaPaceSchedule.self,
            forKey: .paceSchedule
        )?.sanitized ?? .default
        localAPIEnabled = try container.decodeIfPresent(Bool.self, forKey: .localAPIEnabled) ?? false
        let rawLocalAPIPort = try container.decodeIfPresent(
            Int.self,
            forKey: .localAPIPort
        ) ?? Self.defaultLocalAPIPort
        localAPIPort = Self.sanitizeLocalAPIPort(rawLocalAPIPort)
        let rawAddedProviders = try container.decodeIfPresent([String].self, forKey: .addedProviderKeys) ?? []
        addedProviderKeys = Self.sanitizeProviderKeys(rawAddedProviders)
        let rawCustomProviders = try container.decodeIfPresent(
            [CustomProviderEntry].self,
            forKey: .customProviders
        ) ?? []
        customProviders = Self.sanitizeCustomProviders(rawCustomProviders)
        dailySpendCapUSD = try SpendBudgetSanitizer.sanitizeCapUSD(
            container.decodeIfPresent(Double.self, forKey: .dailySpendCapUSD)
        )
        monthlySpendCapUSD = try SpendBudgetSanitizer.sanitizeCapUSD(
            container.decodeIfPresent(Double.self, forKey: .monthlySpendCapUSD)
        )
        agentMonthlySpendCapsUSD = try SpendBudgetSanitizer.sanitizeAgentCapsUSD(
            container.decodeIfPresent([String: Double].self, forKey: .agentMonthlySpendCapsUSD) ?? [:]
        )
        preferredCurrency = (try? container.decodeIfPresent(
            PreferredCurrency.self,
            forKey: .preferredCurrency
        )) ?? .auto
        localRuntimeSettings = (try? container.decodeIfPresent(
            LocalRuntimeSettings.self,
            forKey: .localRuntimeSettings
        ))?.sanitized ?? .default
        hidePersonalInfo = try container.decodeIfPresent(Bool.self, forKey: .hidePersonalInfo) ?? false
        disableKeychainAccess = try container.decodeIfPresent(Bool.self, forKey: .disableKeychainAccess) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(statusBarSourceMode, forKey: .statusBarSourceMode)
        try container.encode(statusBarLayoutMode, forKey: .statusBarLayoutMode)
        try container.encode(statusBarStyle, forKey: .statusBarStyle)
        try container.encode(ringStyle, forKey: .ringStyle)
        try container.encode(readoutMode, forKey: .readoutMode)
        try container.encode(quotaOrientation, forKey: .quotaOrientation)
        try container.encode(resetTimeDisplayStyle, forKey: .resetTimeDisplayStyle)
        try container.encode(Self.sanitizeProviderStyles(providerStyles), forKey: .providerStyles)
        let cleanedHidden = Self.sanitizeKeys(hiddenProviderKeys, limit: nil)
        let hiddenSet = Set(cleanedHidden)
        try container.encode(
            Self.sanitizeKeys(
                statusBarProviderKeys.filter { !hiddenSet.contains(QuotaParser.accountKey(for: $0)) },
                limit: Self.maxStatusBarProviders
            ),
            forKey: .statusBarProviderKeys
        )
        try container.encode(
            Self.sanitizeKeys(
                todayCardProviderKeys.filter { !hiddenSet.contains(QuotaParser.accountKey(for: $0)) },
                limit: nil
            ),
            forKey: .todayCardProviderKeys
        )
        try container.encode(cleanedHidden, forKey: .hiddenProviderKeys)
        let sanitizedHiddenMetrics = Self.sanitizeHiddenMetricLabels(hiddenMetricLabels)
        if !sanitizedHiddenMetrics.isEmpty {
            try container.encode(sanitizedHiddenMetrics, forKey: .hiddenMetricLabels)
        }
        try container.encode(hasCustomized, forKey: .hasCustomized)
        try container.encode(appLanguage, forKey: .appLanguage)
        try container.encode(refreshInterval, forKey: .refreshInterval)
        try container.encode(keepAwakeMode, forKey: .keepAwakeMode)
        try container.encode(
            Self.sanitizeKeepAwakeCooldown(keepAwakeCooldownMinutes),
            forKey: .keepAwakeCooldownMinutes
        )
        try container.encode(keepAwakePreventDisplaySleep, forKey: .keepAwakePreventDisplaySleep)
        try container.encode(globalHotkey?.sanitized, forKey: .globalHotkey)
        try container.encode(providerStatusChecksEnabled, forKey: .providerStatusChecksEnabled)
        try container.encode(paceSchedule.sanitized, forKey: .paceSchedule)
        try container.encode(localAPIEnabled, forKey: .localAPIEnabled)
        try container.encode(Self.sanitizeLocalAPIPort(localAPIPort), forKey: .localAPIPort)
        try container.encode(Self.sanitizeProviderKeys(addedProviderKeys), forKey: .addedProviderKeys)
        try container.encode(Self.sanitizeCustomProviders(customProviders), forKey: .customProviders)
        try encodeSpendCaps(to: &container)
        try container.encode(preferredCurrency, forKey: .preferredCurrency)
        let sanitizedLocalRuntimes = localRuntimeSettings.sanitized
        if sanitizedLocalRuntimes != .default {
            try container.encode(sanitizedLocalRuntimes, forKey: .localRuntimeSettings)
        }
        try container.encode(hidePersonalInfo, forKey: .hidePersonalInfo)
        try container.encode(disableKeychainAccess, forKey: .disableKeychainAccess)
    }

    private func encodeSpendCaps(to container: inout KeyedEncodingContainer<CodingKeys>) throws {
        try container.encodeIfPresent(
            SpendBudgetSanitizer.sanitizeCapUSD(dailySpendCapUSD),
            forKey: .dailySpendCapUSD
        )
        try container.encodeIfPresent(
            SpendBudgetSanitizer.sanitizeCapUSD(monthlySpendCapUSD),
            forKey: .monthlySpendCapUSD
        )
        let sanitizedAgentCaps = SpendBudgetSanitizer.sanitizeAgentCapsUSD(agentMonthlySpendCapsUSD)
        if !sanitizedAgentCaps.isEmpty {
            try container.encode(sanitizedAgentCaps, forKey: .agentMonthlySpendCapsUSD)
        }
    }

    public var defaultProviderStyle: StatusBarProviderStyle {
        StatusBarProviderStyle(quotaStyle: statusBarStyle, ringStyle: ringStyle)
    }

    public func customStyle(forProvider rawKey: String) -> StatusBarProviderStyle? {
        let key = QuotaParser.accountKey(for: rawKey)
        guard !key.isEmpty else { return nil }
        return providerStyles[key]
    }

    public func resolvedStyle(forProvider rawKey: String) -> StatusBarProviderStyle {
        customStyle(forProvider: rawKey) ?? defaultProviderStyle
    }

    public func isProviderHidden(_ rawKey: String) -> Bool {
        let key = QuotaParser.accountKey(for: rawKey)
        return !key.isEmpty && hiddenProviderKeys.contains(key)
    }

    public mutating func hideProvider(_ rawKey: String) {
        let key = QuotaParser.accountKey(for: rawKey)
        guard !key.isEmpty else { return }
        if !hiddenProviderKeys.contains(key) {
            hiddenProviderKeys.append(key)
        }
        statusBarProviderKeys.removeAll { $0 == key }
        todayCardProviderKeys.removeAll { $0 == key }
    }

    public mutating func hideProvider(
        _ rawKey: String,
        detected: [ProviderQuota],
        context: QuotaDefaultContext = .empty
    ) {
        let key = QuotaParser.canonicalKey(for: rawKey)
        guard !key.isEmpty else { return }
        let wasInStatusBar = statusBarProviderKeys.contains(key)
        hideProvider(key)

        guard hasCustomized, wasInStatusBar, statusBarProviderKeys.isEmpty else { return }
        let hiddenSet = Set(hiddenProviderKeys)
        let visibleWindow = Self.uniqueWindowQuotas(from: detected, hiddenSet: hiddenSet)
        guard let replacement = Self.rankWindowQuotas(visibleWindow, context: context).first else { return }
        let replacementKey = replacement.canonicalKey
        statusBarProviderKeys.append(replacementKey)
        todayCardProviderKeys.removeAll { $0 == replacementKey }
    }

    public mutating func unhideProvider(_ rawKey: String) {
        let key = QuotaParser.accountKey(for: rawKey)
        guard !key.isEmpty else { return }
        hiddenProviderKeys.removeAll { $0 == key }
    }

    public mutating func unhideAllProviders() {
        hiddenProviderKeys.removeAll()
    }

    /// Removes all display, hidden, and per-account style references for a deleted account key.
    public mutating func removeAccount(_ rawKey: String) {
        let key = QuotaParser.accountKey(for: rawKey)
        guard !key.isEmpty else { return }
        let removedFromStatusBar = statusBarProviderKeys.contains(key)
        statusBarProviderKeys.removeAll { $0 == key }
        todayCardProviderKeys.removeAll { $0 == key }
        hiddenProviderKeys.removeAll { $0 == key }
        hiddenMetricLabels.removeValue(forKey: key)
        providerStyles.removeValue(forKey: key)
        if removedFromStatusBar, statusBarProviderKeys.isEmpty, todayCardProviderKeys.isEmpty {
            hasCustomized = false
        }
    }

    /// Resolves the ordered list (up to 3) of window-quota providers shown in the menu bar.
    /// When `hasCustomized == false`, prioritizes detected window-quota providers matching
    /// configured subscriptions, then highest recent period token usage, then alphabetical order.
    public func resolvedStatusBarQuotas(
        from detected: [ProviderQuota],
        context: QuotaDefaultContext = .empty
    ) -> [ProviderQuota] {
        let hiddenSet = Set(hiddenProviderKeys)
        let uniqueWindow = Self.uniqueWindowQuotas(from: detected, hiddenSet: hiddenSet)
        let byKey = Dictionary(uniqueWindow.map { ($0.accountKey, $0) }, uniquingKeysWith: { first, _ in first })

        if !hasCustomized {
            let ranked = Self.rankWindowQuotas(uniqueWindow, context: context)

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

        let explicit = Array(
            statusBarProviderKeys
                .compactMap { byKey[$0] }
                .prefix(Self.maxStatusBarProviders)
        )
        if !explicit.isEmpty {
            return explicit
        }
        if statusBarProviderKeys.isEmpty {
            return Array(Self.rankWindowQuotas(uniqueWindow, context: context).prefix(Self.minStatusBarProviders))
        }
        return []
    }

    private static func uniqueWindowQuotas(
        from detected: [ProviderQuota],
        hiddenSet: Set<String>
    ) -> [ProviderQuota] {
        var uniqueWindow: [ProviderQuota] = []
        var seen = Set<String>()
        for quota in detected where quota.hasWindowQuota && !hiddenSet.contains(quota.accountKey) {
            if seen.insert(quota.accountKey).inserted {
                uniqueWindow.append(quota)
            }
        }
        return uniqueWindow
    }

    static func rankWindowQuotas(
        _ quotas: [ProviderQuota],
        context: QuotaDefaultContext
    ) -> [ProviderQuota] {
        quotas.sorted { lhs, rhs in
            let lSub = context.subscribedProviderKeys.contains(lhs.canonicalKey)
            let rSub = context.subscribedProviderKeys.contains(rhs.canonicalKey)
            if lSub != rSub { return lSub }

            let lTok = context.providerTokenUsage[lhs.canonicalKey] ?? 0
            let rTok = context.providerTokenUsage[rhs.canonicalKey] ?? 0
            if lTok != rTok { return lTok > rTok }

            if lhs.canonicalKey != rhs.canonicalKey {
                return lhs.canonicalKey < rhs.canonicalKey
            }
            let lDefault = lhs.accountKey == lhs.canonicalKey
            let rDefault = rhs.accountKey == rhs.canonicalKey
            if lDefault != rDefault { return lDefault }
            return lhs.accountKey < rhs.accountKey
        }
    }

    /// Resolves supplementary quotas for the Today card: opt-in only, and strictly
    /// excludes any provider currently shown in the menu bar.
    public func resolvedTodayCardQuotas(
        from detected: [ProviderQuota],
        context: QuotaDefaultContext = .empty
    ) -> [ProviderQuota] {
        guard hasCustomized else { return [] }
        let hiddenSet = Set(hiddenProviderKeys)
        let statusBarKeys = Set(resolvedStatusBarQuotas(from: detected, context: context).map(\.accountKey))
        let byKey = Dictionary(
            detected
                .filter { !$0.metrics.isEmpty && !hiddenSet.contains($0.accountKey) }
                .map { ($0.accountKey, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return todayCardProviderKeys.compactMap { key in
            guard !hiddenSet.contains(key), !statusBarKeys.contains(key) else { return nil }
            return byKey[key]
        }
    }

    /// Combined active tracked quotas (menu bar + Today card) for tooltips.
    public func activeTrackedQuotas(
        from detected: [ProviderQuota],
        context: QuotaDefaultContext = .empty
    ) -> [ProviderQuota] {
        resolvedStatusBarQuotas(from: detected, context: context)
            + resolvedTodayCardQuotas(from: detected, context: context)
    }

    public mutating func materializeDefaultsIfNeeded(
        from detected: [ProviderQuota],
        context: QuotaDefaultContext = .empty
    ) {
        guard !hasCustomized else { return }
        statusBarProviderKeys = resolvedStatusBarQuotas(from: detected, context: context).map(\.accountKey)
        todayCardProviderKeys = []
        hasCustomized = true
    }

    public var showsLiveResetCountdownInStatusBar: Bool {
        readoutMode.showsResetCountdown && resetTimeDisplayStyle.displaysCountdown
    }

    public mutating func setStatusBarSourceMode(_ mode: StatusBarQuotaSourceMode) {
        statusBarSourceMode = mode
    }

    public mutating func setReadoutMode(_ mode: StatusBarReadoutMode) {
        readoutMode = mode
    }

    public mutating func setQuotaOrientation(_ orientation: StatusBarQuotaOrientation) {
        quotaOrientation = orientation
    }

    public mutating func setResetTimeDisplayStyle(_ style: ResetTimeDisplayStyle) {
        resetTimeDisplayStyle = style
    }

    public mutating func setDefaultProviderStyle(_ style: StatusBarProviderStyle) {
        statusBarStyle = style.quotaStyle
        switch style {
        case .rainbowRings:
            ringStyle = .rainbowSegments
        case .progressiveRings:
            ringStyle = .progressiveRainbow
        case .monochromeRings, .monochromeBars:
            ringStyle = .monochrome
        case .bars:
            if ringStyle == .monochrome {
                ringStyle = .rainbowSegments
            }
        }
    }

    public mutating func setProviderStyle(_ style: StatusBarProviderStyle?, forProvider rawKey: String) {
        let key = QuotaParser.accountKey(for: rawKey)
        guard !key.isEmpty else { return }
        if let style {
            providerStyles[key] = style
        } else {
            providerStyles.removeValue(forKey: key)
        }
    }

    public mutating func toggleStatusBarProvider(
        _ rawKey: String,
        detected: [ProviderQuota],
        context: QuotaDefaultContext = .empty
    ) {
        let key = QuotaParser.accountKey(for: rawKey)
        guard !key.isEmpty, !isProviderHidden(key) else { return }
        materializeDefaultsIfNeeded(from: detected, context: context)

        let activeWindowKeys = Set(
            detected
                .filter { $0.hasWindowQuota && !isProviderHidden($0.accountKey) }
                .map(\.accountKey)
        )

        if let index = statusBarProviderKeys.firstIndex(of: key) {
            var remaining = statusBarProviderKeys
            remaining.remove(at: index)
            // Keep at least 1 active provider when any window provider is available
            let activeBefore = statusBarProviderKeys.filter { activeWindowKeys.contains($0) }.count
            let activeAfter = remaining.filter { activeWindowKeys.contains($0) }.count
            if statusBarProviderKeys.count <= Self.minStatusBarProviders {
                return
            }
            if activeBefore > 0, activeAfter == 0 {
                return
            }
            statusBarProviderKeys = remaining
        } else {
            guard statusBarProviderKeys.count < Self.maxStatusBarProviders else { return }
            statusBarProviderKeys.append(key)
        }
    }

    public mutating func moveStatusBarProvider(
        _ rawKey: String,
        offset: Int,
        detected: [ProviderQuota],
        context: QuotaDefaultContext = .empty
    ) {
        materializeDefaultsIfNeeded(from: detected, context: context)
        let key = QuotaParser.accountKey(for: rawKey)
        guard let index = statusBarProviderKeys.firstIndex(of: key) else { return }
        let target = index + offset
        guard statusBarProviderKeys.indices.contains(target), target != index else { return }
        statusBarProviderKeys.swapAt(index, target)
    }

    public mutating func toggleTodayCardProvider(
        _ rawKey: String,
        detected: [ProviderQuota],
        context: QuotaDefaultContext = .empty
    ) {
        let key = QuotaParser.accountKey(for: rawKey)
        guard !key.isEmpty, !isProviderHidden(key) else { return }
        materializeDefaultsIfNeeded(from: detected, context: context)
        let statusBarKeys = Set(resolvedStatusBarQuotas(from: detected, context: context).map(\.accountKey))
        guard !statusBarKeys.contains(key) else { return }

        if let index = todayCardProviderKeys.firstIndex(of: key) {
            todayCardProviderKeys.remove(at: index)
        } else {
            todayCardProviderKeys.append(key)
        }
    }

    public mutating func setRefreshInterval(_ interval: RefreshInterval) {
        refreshInterval = interval
    }

    public mutating func setAppLanguage(_ language: AppLanguagePreference) {
        appLanguage = language
    }

    public mutating func setKeepAwakeMode(_ mode: KeepAwakeMode) {
        keepAwakeMode = mode
    }

    public mutating func setKeepAwakeCooldownMinutes(_ minutes: Int) {
        keepAwakeCooldownMinutes = Self.sanitizeKeepAwakeCooldown(minutes)
    }

    public mutating func setKeepAwakePreventDisplaySleep(_ prevent: Bool) {
        keepAwakePreventDisplaySleep = prevent
    }

    public mutating func setGlobalHotkey(_ hotkey: GlobalHotkey?) {
        globalHotkey = hotkey?.sanitized
    }

    public mutating func setProviderStatusChecksEnabled(_ enabled: Bool) {
        providerStatusChecksEnabled = enabled
    }

    public mutating func setPreferredCurrency(_ currency: PreferredCurrency) {
        preferredCurrency = currency
    }

    public mutating func setPaceSchedule(_ schedule: QuotaPaceSchedule) {
        paceSchedule = schedule.sanitized
    }

    public mutating func setLocalAPIEnabled(_ enabled: Bool) {
        localAPIEnabled = enabled
    }

    public mutating func setLocalAPIPort(_ port: Int) {
        localAPIPort = Self.sanitizeLocalAPIPort(port)
    }

    public mutating func setDisableKeychainAccess(_ disabled: Bool) {
        disableKeychainAccess = disabled
    }

    public mutating func addProviderKey(_ rawKey: String) {
        let key = ProviderCatalog.normalizeProviderKey(rawKey)
        guard !key.isEmpty, !addedProviderKeys.contains(key) else { return }
        addedProviderKeys.append(key)
    }

    public mutating func removeAddedProviderKey(_ rawKey: String) {
        let key = ProviderCatalog.normalizeProviderKey(rawKey)
        addedProviderKeys.removeAll { $0 == key }
    }

    @discardableResult
    public mutating func addCustomProvider(displayName: String) -> CustomProviderEntry? {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let existing = customProviders.first(where: {
            $0.displayName.caseInsensitiveCompare(trimmed) == .orderedSame
        }) {
            return existing
        }
        let reservedKeys = Set(customProviders.map(\.key))
            .union(addedProviderKeys)
            .union(ProviderCatalog.allEntries.map(\.key))
        let key = ProviderCatalog.slugKey(for: trimmed, existingKeys: reservedKeys)
        let entry = CustomProviderEntry(key: key, displayName: trimmed)
        customProviders.append(entry)
        return entry
    }

    public mutating func removeCustomProvider(key rawKey: String) {
        let key = ProviderCatalog.normalizeProviderKey(rawKey)
        customProviders.removeAll { $0.key == key }
        addedProviderKeys.removeAll { $0 == key }
    }

    public var sanitized: QuotaDisplaySettings {
        QuotaDisplaySettings(
            statusBarSourceMode: statusBarSourceMode,
            statusBarLayoutMode: statusBarLayoutMode,
            statusBarStyle: statusBarStyle,
            ringStyle: ringStyle,
            readoutMode: readoutMode,
            quotaOrientation: quotaOrientation,
            resetTimeDisplayStyle: resetTimeDisplayStyle,
            providerStyles: providerStyles,
            statusBarProviderKeys: statusBarProviderKeys,
            todayCardProviderKeys: todayCardProviderKeys,
            hiddenProviderKeys: hiddenProviderKeys,
            hiddenMetricLabels: hiddenMetricLabels,
            hasCustomized: hasCustomized,
            appLanguage: appLanguage,
            refreshInterval: refreshInterval,
            keepAwakeMode: keepAwakeMode,
            keepAwakeCooldownMinutes: keepAwakeCooldownMinutes,
            keepAwakePreventDisplaySleep: keepAwakePreventDisplaySleep,
            globalHotkey: globalHotkey?.sanitized,
            providerStatusChecksEnabled: providerStatusChecksEnabled,
            paceSchedule: paceSchedule.sanitized,
            localAPIEnabled: localAPIEnabled,
            localAPIPort: localAPIPort,
            addedProviderKeys: addedProviderKeys,
            customProviders: customProviders,
            dailySpendCapUSD: dailySpendCapUSD,
            monthlySpendCapUSD: monthlySpendCapUSD,
            agentMonthlySpendCapsUSD: agentMonthlySpendCapsUSD,
            preferredCurrency: preferredCurrency,
            localRuntimeSettings: localRuntimeSettings.sanitized,
            hidePersonalInfo: hidePersonalInfo,
            disableKeychainAccess: disableKeychainAccess
        )
    }

    private static func sanitizeProviderStyles(
        _ raw: [String: StatusBarProviderStyle]
    ) -> [String: StatusBarProviderStyle] {
        var result: [String: StatusBarProviderStyle] = [:]
        let orderedKeys = raw.keys.sorted { lhs, rhs in
            let lhsCanonical = QuotaParser.accountKey(for: lhs) == lhs
            let rhsCanonical = QuotaParser.accountKey(for: rhs) == rhs
            if lhsCanonical != rhsCanonical {
                return lhsCanonical
            }
            return lhs < rhs
        }
        for rawKey in orderedKeys {
            let key = QuotaParser.accountKey(for: rawKey)
            guard !key.isEmpty, result[key] == nil else { continue }
            result[key] = raw[rawKey]
        }
        return result
    }

    private static func sanitizeKeys(_ raw: [String], limit: Int?) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for item in raw {
            let key = QuotaParser.accountKey(for: item)
            guard !key.isEmpty, seen.insert(key).inserted else { continue }
            result.append(key)
            if let limit, result.count >= limit { break }
        }
        return result
    }

    private static func sanitizeProviderKeys(_ raw: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for item in raw {
            let key = ProviderCatalog.normalizeProviderKey(item)
            guard !key.isEmpty, seen.insert(key).inserted else { continue }
            result.append(key)
        }
        return result
    }

    private static func sanitizeCustomProviders(_ raw: [CustomProviderEntry]) -> [CustomProviderEntry] {
        var seen = Set<String>()
        var result: [CustomProviderEntry] = []
        for item in raw {
            guard let clean = item.sanitized, seen.insert(clean.key).inserted else { continue }
            result.append(clean)
        }
        return result
    }
}
