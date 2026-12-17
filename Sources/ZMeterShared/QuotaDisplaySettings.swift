import Foundation

/// Visual presentation style for the 5h/weekly quota gauges in the macOS menu bar and widgets.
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

/// Complete visual presentation style for a single tracked provider in the menu bar and widgets.
public enum StatusBarProviderStyle: String, Codable, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case rainbowRings
    case progressiveRings
    case monochromeRings
    case bars

    public var id: String { rawValue }

    public var quotaStyle: StatusBarQuotaStyle {
        switch self {
        case .rainbowRings, .progressiveRings, .monochromeRings: .rings
        case .bars: .bars
        }
    }

    public var ringStyle: StatusBarRingStyle? {
        switch self {
        case .rainbowRings: .rainbowSegments
        case .progressiveRings: .progressiveRainbow
        case .monochromeRings: .monochrome
        case .bars: nil
        }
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
    public let subscribedProviderKeys: Set<String>
    public let providerTokenUsage: [String: Int]

    public static let empty = QuotaDefaultContext(subscribedProviderKeys: [], providerTokenUsage: [:])

    public init(
        subscribedProviderKeys: Set<String> = [],
        providerTokenUsage: [String: Int] = [:]
    ) {
        self.subscribedProviderKeys = Set(
            subscribedProviderKeys
                .map { QuotaProviderKey.subscriptionCanonicalKey(for: $0) }
                .filter { !$0.isEmpty }
        )
        var normalizedUsage: [String: Int] = [:]
        for (rawKey, tokens) in providerTokenUsage where tokens > 0 {
            let key = QuotaProviderKey.subscriptionCanonicalKey(for: rawKey)
            guard !key.isEmpty else { continue }
            normalizedUsage[key, default: 0] += tokens
        }
        self.providerTokenUsage = normalizedUsage
    }
}

/// User-configured quota display preferences for the macOS menu bar,
/// Today card, and native WidgetKit widgets.
public struct QuotaDisplaySettings: Codable, Equatable, Sendable {
    public static let maxStatusBarProviders = 3
    public static let minStatusBarProviders = 1
    public static let defaultActiveQuotaCount = 2
    public static let thresholdPresets = [25, 15, 10]
    public static let defaultLowThresholdPercent = 15

    public var statusBarStyle: StatusBarQuotaStyle = .rings
    public var ringStyle: StatusBarRingStyle = .rainbowSegments
    public var providerStyles: [String: StatusBarProviderStyle] = [:]
    public var statusBarProviderKeys: [String] = []
    public var todayCardProviderKeys: [String] = []
    public var hasCustomized: Bool = false
    public var alertsEnabled: Bool = false
    public var lowThresholdPercent: Int = QuotaDisplaySettings.defaultLowThresholdPercent
    public var notifyOnReset: Bool = true

    public static let `default` = QuotaDisplaySettings()

    public init(
        statusBarStyle: StatusBarQuotaStyle = .rings,
        ringStyle: StatusBarRingStyle = .rainbowSegments,
        providerStyles: [String: StatusBarProviderStyle] = [:],
        statusBarProviderKeys: [String] = [],
        todayCardProviderKeys: [String] = [],
        hasCustomized: Bool = false,
        alertsEnabled: Bool = false,
        lowThresholdPercent: Int = QuotaDisplaySettings.defaultLowThresholdPercent,
        notifyOnReset: Bool = true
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
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        statusBarStyle = try container.decodeIfPresent(StatusBarQuotaStyle.self, forKey: .statusBarStyle) ?? .rings
        ringStyle = try container.decodeIfPresent(StatusBarRingStyle.self, forKey: .ringStyle) ?? .rainbowSegments
        let rawStyles = try container.decodeIfPresent(
            [String: StatusBarProviderStyle].self,
            forKey: .providerStyles
        ) ?? [:]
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
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(statusBarStyle, forKey: .statusBarStyle)
        try container.encode(ringStyle, forKey: .ringStyle)
        try container.encode(Self.sanitizeProviderStyles(providerStyles), forKey: .providerStyles)
        try container.encode(
            Self.sanitizeKeys(statusBarProviderKeys, limit: Self.maxStatusBarProviders),
            forKey: .statusBarProviderKeys
        )
        try container.encode(Self.sanitizeKeys(todayCardProviderKeys, limit: nil), forKey: .todayCardProviderKeys)
        try container.encode(hasCustomized, forKey: .hasCustomized)
        try container.encode(alertsEnabled, forKey: .alertsEnabled)
        try container.encode(Self.sanitizeThreshold(lowThresholdPercent), forKey: .lowThresholdPercent)
        try container.encode(notifyOnReset, forKey: .notifyOnReset)
    }

    public var sanitized: QuotaDisplaySettings {
        QuotaDisplaySettings(
            statusBarStyle: statusBarStyle,
            ringStyle: ringStyle,
            providerStyles: providerStyles,
            statusBarProviderKeys: statusBarProviderKeys,
            todayCardProviderKeys: todayCardProviderKeys,
            hasCustomized: hasCustomized,
            alertsEnabled: alertsEnabled,
            lowThresholdPercent: lowThresholdPercent,
            notifyOnReset: notifyOnReset
        )
    }

    public static func sanitizeThreshold(_ value: Int) -> Int {
        thresholdPresets.contains(value) ? value : defaultLowThresholdPercent
    }

    private static func sanitizeProviderStyles(
        _ raw: [String: StatusBarProviderStyle]
    ) -> [String: StatusBarProviderStyle] {
        var result: [String: StatusBarProviderStyle] = [:]
        let orderedKeys = raw.keys.sorted { lhs, rhs in
            let lhsCanonical = QuotaProviderKey.canonicalKey(for: lhs) == lhs
            let rhsCanonical = QuotaProviderKey.canonicalKey(for: rhs) == rhs
            if lhsCanonical != rhsCanonical {
                return lhsCanonical
            }
            return lhs < rhs
        }
        for rawKey in orderedKeys {
            let key = QuotaProviderKey.canonicalKey(for: rawKey)
            guard !key.isEmpty, result[key] == nil else { continue }
            result[key] = raw[rawKey]
        }
        return result
    }

    private static func sanitizeKeys(_ raw: [String], limit: Int?) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for item in raw {
            let key = QuotaProviderKey.canonicalKey(for: item)
            guard !key.isEmpty, seen.insert(key).inserted else { continue }
            result.append(key)
            if let limit, result.count >= limit { break }
        }
        return result
    }
}
