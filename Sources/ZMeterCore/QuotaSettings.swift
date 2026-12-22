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
    public static let thresholdPresets = [25, 15, 10]
    public static let defaultLowThresholdPercent = 15

    public var statusBarStyle: StatusBarQuotaStyle = .rings
    public var ringStyle: StatusBarRingStyle = .rainbowSegments
    public var readoutMode: StatusBarReadoutMode = .tokens
    public var quotaOrientation: StatusBarQuotaOrientation = .remaining
    public var providerStyles: [String: StatusBarProviderStyle] = [:]
    public var statusBarProviderKeys: [String] = []
    public var todayCardProviderKeys: [String] = []
    public var hiddenProviderKeys: [String] = []
    public var hasCustomized: Bool = false
    public var alertsEnabled: Bool = false
    public var lowThresholdPercent: Int = QuotaDisplaySettings.defaultLowThresholdPercent
    public var notifyOnReset: Bool = true
    public var refreshInterval: RefreshInterval = .auto

    public static let `default` = QuotaDisplaySettings()

    public init(
        statusBarStyle: StatusBarQuotaStyle = .rings,
        ringStyle: StatusBarRingStyle = .rainbowSegments,
        readoutMode: StatusBarReadoutMode = .tokens,
        quotaOrientation: StatusBarQuotaOrientation = .remaining,
        providerStyles: [String: StatusBarProviderStyle] = [:],
        statusBarProviderKeys: [String] = [],
        todayCardProviderKeys: [String] = [],
        hiddenProviderKeys: [String] = [],
        hasCustomized: Bool = false,
        alertsEnabled: Bool = false,
        lowThresholdPercent: Int = QuotaDisplaySettings.defaultLowThresholdPercent,
        notifyOnReset: Bool = true,
        refreshInterval: RefreshInterval = .auto
    ) {
        self.statusBarStyle = statusBarStyle
        self.ringStyle = ringStyle
        self.readoutMode = readoutMode
        self.quotaOrientation = quotaOrientation
        self.providerStyles = Self.sanitizeProviderStyles(providerStyles)
        let cleanedHidden = Self.sanitizeKeys(hiddenProviderKeys, limit: nil)
        let hiddenSet = Set(cleanedHidden)
        self.hiddenProviderKeys = cleanedHidden
        self.statusBarProviderKeys = Self.sanitizeKeys(
            statusBarProviderKeys.filter { !hiddenSet.contains(QuotaParser.canonicalKey(for: $0)) },
            limit: Self.maxStatusBarProviders
        )
        self.todayCardProviderKeys = Self.sanitizeKeys(
            todayCardProviderKeys.filter { !hiddenSet.contains(QuotaParser.canonicalKey(for: $0)) },
            limit: nil
        )
        self.hasCustomized = hasCustomized
        self.alertsEnabled = alertsEnabled
        self.lowThresholdPercent = Self.sanitizeThreshold(lowThresholdPercent)
        self.notifyOnReset = notifyOnReset
        self.refreshInterval = refreshInterval
    }

    private enum CodingKeys: String, CodingKey {
        case statusBarStyle
        case ringStyle
        case readoutMode
        case quotaOrientation
        case providerStyles
        case statusBarProviderKeys
        case todayCardProviderKeys
        case hiddenProviderKeys
        case hasCustomized
        case alertsEnabled
        case lowThresholdPercent
        case notifyOnReset
        case refreshInterval
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        statusBarStyle = try container.decodeIfPresent(StatusBarQuotaStyle.self, forKey: .statusBarStyle) ?? .rings
        ringStyle = try container.decodeIfPresent(StatusBarRingStyle.self, forKey: .ringStyle) ?? .rainbowSegments
        readoutMode = try container.decodeIfPresent(StatusBarReadoutMode.self, forKey: .readoutMode) ?? .tokens
        quotaOrientation = try container.decodeIfPresent(
            StatusBarQuotaOrientation.self,
            forKey: .quotaOrientation
        ) ?? .remaining
        let rawStyles = try container
            .decodeIfPresent([String: StatusBarProviderStyle].self, forKey: .providerStyles) ?? [:]
        providerStyles = Self.sanitizeProviderStyles(rawStyles)
        let rawHidden = try container.decodeIfPresent([String].self, forKey: .hiddenProviderKeys) ?? []
        let cleanedHidden = Self.sanitizeKeys(rawHidden, limit: nil)
        let hiddenSet = Set(cleanedHidden)
        hiddenProviderKeys = cleanedHidden
        let rawBar = try container.decodeIfPresent([String].self, forKey: .statusBarProviderKeys) ?? []
        let rawToday = try container.decodeIfPresent([String].self, forKey: .todayCardProviderKeys) ?? []
        statusBarProviderKeys = Self.sanitizeKeys(
            rawBar.filter { !hiddenSet.contains(QuotaParser.canonicalKey(for: $0)) },
            limit: Self.maxStatusBarProviders
        )
        todayCardProviderKeys = Self.sanitizeKeys(
            rawToday.filter { !hiddenSet.contains(QuotaParser.canonicalKey(for: $0)) },
            limit: nil
        )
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

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(statusBarStyle, forKey: .statusBarStyle)
        try container.encode(ringStyle, forKey: .ringStyle)
        try container.encode(readoutMode, forKey: .readoutMode)
        try container.encode(quotaOrientation, forKey: .quotaOrientation)
        try container.encode(Self.sanitizeProviderStyles(providerStyles), forKey: .providerStyles)
        let cleanedHidden = Self.sanitizeKeys(hiddenProviderKeys, limit: nil)
        let hiddenSet = Set(cleanedHidden)
        try container.encode(
            Self.sanitizeKeys(
                statusBarProviderKeys.filter { !hiddenSet.contains(QuotaParser.canonicalKey(for: $0)) },
                limit: Self.maxStatusBarProviders
            ),
            forKey: .statusBarProviderKeys
        )
        try container.encode(
            Self.sanitizeKeys(
                todayCardProviderKeys.filter { !hiddenSet.contains(QuotaParser.canonicalKey(for: $0)) },
                limit: nil
            ),
            forKey: .todayCardProviderKeys
        )
        try container.encode(cleanedHidden, forKey: .hiddenProviderKeys)
        try container.encode(hasCustomized, forKey: .hasCustomized)
        try container.encode(alertsEnabled, forKey: .alertsEnabled)
        try container.encode(Self.sanitizeThreshold(lowThresholdPercent), forKey: .lowThresholdPercent)
        try container.encode(notifyOnReset, forKey: .notifyOnReset)
        try container.encode(refreshInterval, forKey: .refreshInterval)
    }

    public var defaultProviderStyle: StatusBarProviderStyle {
        StatusBarProviderStyle(quotaStyle: statusBarStyle, ringStyle: ringStyle)
    }

    public func customStyle(forProvider rawKey: String) -> StatusBarProviderStyle? {
        let key = QuotaParser.canonicalKey(for: rawKey)
        guard !key.isEmpty else { return nil }
        return providerStyles[key]
    }

    public func resolvedStyle(forProvider rawKey: String) -> StatusBarProviderStyle {
        customStyle(forProvider: rawKey) ?? defaultProviderStyle
    }

    public func hasCustomStyles(for keys: [String]) -> Bool {
        keys.contains { customStyle(forProvider: $0) != nil }
    }

    public func isProviderHidden(_ rawKey: String) -> Bool {
        let key = QuotaParser.canonicalKey(for: rawKey)
        return !key.isEmpty && hiddenProviderKeys.contains(key)
    }

    public mutating func hideProvider(_ rawKey: String) {
        let key = QuotaParser.canonicalKey(for: rawKey)
        guard !key.isEmpty else { return }
        if !hiddenProviderKeys.contains(key) {
            hiddenProviderKeys.append(key)
        }
        statusBarProviderKeys.removeAll { $0 == key }
        todayCardProviderKeys.removeAll { $0 == key }
    }

    public mutating func unhideProvider(_ rawKey: String) {
        let key = QuotaParser.canonicalKey(for: rawKey)
        guard !key.isEmpty else { return }
        hiddenProviderKeys.removeAll { $0 == key }
    }

    public mutating func unhideAllProviders() {
        hiddenProviderKeys.removeAll()
    }

    /// Resolves the ordered list (up to 3) of window-quota providers shown in the menu bar.
    /// When `hasCustomized == false`, prioritizes detected window-quota providers matching
    /// configured subscriptions, then highest recent period token usage, then alphabetical order.
    public func resolvedStatusBarQuotas(
        from detected: [ProviderQuota],
        context: QuotaDefaultContext = .empty
    ) -> [ProviderQuota] {
        let hiddenSet = Set(hiddenProviderKeys)
        let windowDetected = detected.filter { $0.hasWindowQuota && !hiddenSet.contains($0.canonicalKey) }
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
    public func resolvedTodayCardQuotas(
        from detected: [ProviderQuota],
        context: QuotaDefaultContext = .empty
    ) -> [ProviderQuota] {
        guard hasCustomized else { return [] }
        let hiddenSet = Set(hiddenProviderKeys)
        let statusBarKeys = Set(resolvedStatusBarQuotas(from: detected, context: context).map(\.canonicalKey))
        let byKey = Dictionary(
            detected
                .filter { !$0.metrics.isEmpty && !hiddenSet.contains($0.canonicalKey) }
                .map { ($0.canonicalKey, $0) },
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
        statusBarProviderKeys = resolvedStatusBarQuotas(from: detected, context: context).map(\.canonicalKey)
        todayCardProviderKeys = []
        hasCustomized = true
    }

    public mutating func setStyle(_ style: StatusBarQuotaStyle) {
        statusBarStyle = style
    }

    public mutating func setRingStyle(_ style: StatusBarRingStyle) {
        ringStyle = style
    }

    public mutating func setReadoutMode(_ mode: StatusBarReadoutMode) {
        readoutMode = mode
    }

    public mutating func setQuotaOrientation(_ orientation: StatusBarQuotaOrientation) {
        quotaOrientation = orientation
    }

    public mutating func setProviderStyle(_ style: StatusBarProviderStyle?, forProvider rawKey: String) {
        let key = QuotaParser.canonicalKey(for: rawKey)
        guard !key.isEmpty else { return }
        if let style {
            providerStyles[key] = style
        } else {
            providerStyles.removeValue(forKey: key)
        }
    }

    public mutating func clearProviderStyles() {
        providerStyles.removeAll()
    }

    public mutating func toggleStatusBarProvider(
        _ rawKey: String,
        detected: [ProviderQuota],
        context: QuotaDefaultContext = .empty
    ) {
        let key = QuotaParser.canonicalKey(for: rawKey)
        guard !key.isEmpty, !isProviderHidden(key) else { return }
        materializeDefaultsIfNeeded(from: detected, context: context)

        let activeWindowKeys = Set(
            detected
                .filter { $0.hasWindowQuota && !isProviderHidden($0.canonicalKey) }
                .map(\.canonicalKey)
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
        let key = QuotaParser.canonicalKey(for: rawKey)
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
        let key = QuotaParser.canonicalKey(for: rawKey)
        guard !key.isEmpty, !isProviderHidden(key) else { return }
        materializeDefaultsIfNeeded(from: detected, context: context)
        let statusBarKeys = Set(resolvedStatusBarQuotas(from: detected, context: context).map(\.canonicalKey))
        guard !statusBarKeys.contains(key) else { return }

        if let index = todayCardProviderKeys.firstIndex(of: key) {
            todayCardProviderKeys.remove(at: index)
        } else {
            todayCardProviderKeys.append(key)
        }
    }

    public mutating func setAlertsEnabled(_ enabled: Bool) {
        alertsEnabled = enabled
    }

    public mutating func setLowThresholdPercent(_ percent: Int) {
        lowThresholdPercent = Self.sanitizeThreshold(percent)
    }

    public mutating func setNotifyOnReset(_ enabled: Bool) {
        notifyOnReset = enabled
    }

    public mutating func setRefreshInterval(_ interval: RefreshInterval) {
        refreshInterval = interval
    }

    public var sanitized: QuotaDisplaySettings {
        QuotaDisplaySettings(
            statusBarStyle: statusBarStyle,
            ringStyle: ringStyle,
            readoutMode: readoutMode,
            quotaOrientation: quotaOrientation,
            providerStyles: providerStyles,
            statusBarProviderKeys: statusBarProviderKeys,
            todayCardProviderKeys: todayCardProviderKeys,
            hiddenProviderKeys: hiddenProviderKeys,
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

    public static func sanitizeThreshold(_ value: Int) -> Int {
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

public enum QuotaDisplayPersistence {
    public static let defaultsKey = "quotaDisplaySettings.v1"

    public static func load(from defaults: UserDefaults = .standard) -> QuotaDisplaySettings {
        guard let data = defaults.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode(QuotaDisplaySettings.self, from: data) else
        {
            return .default
        }
        return decoded.sanitized
    }

    public static func save(_ settings: QuotaDisplaySettings, to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(settings.sanitized) else { return }
        defaults.set(data, forKey: defaultsKey)
    }
}

/// ANSI terminal color mode for `zmeter statusline`.
public enum StatuslineANSIMode: String, Codable, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case off
    case basic
    case pace

    public var id: String { rawValue }

    public func displayTitle(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .off: L("Off", chinese: chinese)
        case .basic: L("Basic", chinese: chinese)
        case .pace: L("Pace", chinese: chinese)
        }
    }
}

/// Toggleable segments for the configurable `zmeter statusline` output.
public enum StatuslineSegment: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case session5h
    case weekly7d
    case progressBar
    case resetTime
    case cost
    case pace
    case tokens

    public var id: String { rawValue }

    public func displayTitle(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .session5h: L("5h Quota", chinese: chinese)
        case .weekly7d: L("7d Quota", chinese: chinese)
        case .progressBar: L("Progress Bar", chinese: chinese)
        case .resetTime: L("Reset Time", chinese: chinese)
        case .cost: L("Cost", chinese: chinese)
        case .pace: L("Pace", chinese: chinese)
        case .tokens: L("Tokens", chinese: chinese)
        }
    }
}

/// Shared statusline configuration read by both the macOS Settings builder and `zmeter statusline`.
public struct StatuslineConfig: Codable, Equatable, Sendable {
    public var show5h: Bool = true
    public var show7d: Bool = true
    public var showProgressBar: Bool = false
    public var showPace: Bool = false
    public var showResetCountdown: Bool = false
    public var showTokens: Bool = true
    public var showCost: Bool = false
    public var ansiMode: StatuslineANSIMode = .off
    public var providerFilter: String?

    public static let `default` = StatuslineConfig()

    public init(
        show5h: Bool = true,
        show7d: Bool = true,
        showProgressBar: Bool = false,
        showPace: Bool = false,
        showResetCountdown: Bool = false,
        showTokens: Bool = true,
        showCost: Bool = false,
        ansiMode: StatuslineANSIMode = .off,
        providerFilter: String? = nil
    ) {
        self.show5h = show5h
        self.show7d = show7d
        self.showProgressBar = showProgressBar
        self.showPace = showPace
        self.showResetCountdown = showResetCountdown
        self.showTokens = showTokens
        self.showCost = showCost
        self.ansiMode = ansiMode
        self.providerFilter = Self.sanitizeProviderFilter(providerFilter)
    }

    private enum CodingKeys: String, CodingKey {
        case show5h
        case show7d
        case showProgressBar
        case showPace
        case showResetCountdown
        case showTokens
        case showCost
        case ansiMode
        case providerFilter
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        show5h = try container.decodeIfPresent(Bool.self, forKey: .show5h) ?? true
        show7d = try container.decodeIfPresent(Bool.self, forKey: .show7d) ?? true
        showProgressBar = try container.decodeIfPresent(Bool.self, forKey: .showProgressBar) ?? false
        showPace = try container.decodeIfPresent(Bool.self, forKey: .showPace) ?? false
        showResetCountdown = try container.decodeIfPresent(Bool.self, forKey: .showResetCountdown) ?? false
        showTokens = try container.decodeIfPresent(Bool.self, forKey: .showTokens) ?? true
        showCost = try container.decodeIfPresent(Bool.self, forKey: .showCost) ?? false
        ansiMode = try container.decodeIfPresent(StatuslineANSIMode.self, forKey: .ansiMode) ?? .off
        let rawFilter = try container.decodeIfPresent(String.self, forKey: .providerFilter)
        providerFilter = Self.sanitizeProviderFilter(rawFilter)
    }

    public func isEnabled(_ segment: StatuslineSegment) -> Bool {
        switch segment {
        case .session5h: show5h
        case .weekly7d: show7d
        case .progressBar: showProgressBar
        case .resetTime: showResetCountdown
        case .cost: showCost
        case .pace: showPace
        case .tokens: showTokens
        }
    }

    public mutating func toggle(_ segment: StatuslineSegment) {
        switch segment {
        case .session5h: show5h.toggle()
        case .weekly7d: show7d.toggle()
        case .progressBar: showProgressBar.toggle()
        case .resetTime: showResetCountdown.toggle()
        case .cost: showCost.toggle()
        case .pace: showPace.toggle()
        case .tokens: showTokens.toggle()
        }
    }

    public var sanitized: StatuslineConfig {
        StatuslineConfig(
            show5h: show5h,
            show7d: show7d,
            showProgressBar: showProgressBar,
            showPace: showPace,
            showResetCountdown: showResetCountdown,
            showTokens: showTokens,
            showCost: showCost,
            ansiMode: ansiMode,
            providerFilter: providerFilter
        )
    }

    private static func sanitizeProviderFilter(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let key = SubscriptionAttribution.canonicalKey(for: raw)
        return key.isEmpty ? nil : key
    }
}

public enum StatuslineConfigPersistence {
    public static let defaultsKey = "statuslineConfig.v1"

    public static func load(from defaults: UserDefaults = ZMeterDefaults.shared) -> StatuslineConfig {
        guard let data = defaults.data(forKey: defaultsKey) else { return .default }
        guard let decoded = try? JSONDecoder().decode(StatuslineConfig.self, from: data) else {
            return .default
        }
        return decoded.sanitized
    }

    public static func save(_ config: StatuslineConfig, to defaults: UserDefaults = ZMeterDefaults.shared) {
        guard let data = try? JSONEncoder().encode(config.sanitized) else { return }
        defaults.set(data, forKey: defaultsKey)
    }
}
