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

/// Output payload format for a configured quota alert webhook destination.
public enum WebhookDestinationFormat: String, Codable, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case slack
    case json

    public var id: String { rawValue }

    public func displayTitle(chinese _: Bool = prefersChinese) -> String {
        switch self {
        case .slack: "Slack"
        case .json: "JSON"
        }
    }
}

/// Non-secret metadata for a webhook alert destination persisted in `QuotaDisplaySettings`.
/// The destination URL is stored exclusively in macOS Keychain under `keychainAccount`.
public struct WebhookDestination: Codable, Identifiable, Equatable, Hashable, Sendable {
    public let id: UUID
    public var label: String
    public var format: WebhookDestinationFormat
    public var isEnabled: Bool
    /// Optional canonical provider key filter. `nil` matches all active providers.
    public var providerKey: String?

    public init(
        id: UUID = UUID(),
        label: String = "",
        format: WebhookDestinationFormat = .slack,
        isEnabled: Bool = true,
        providerKey: String? = nil
    ) {
        self.id = id
        self.label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        self.format = format
        self.isEnabled = isEnabled
        self.providerKey = Self.normalizeProviderKey(providerKey)
    }

    public var keychainAccount: String {
        KeychainStore.webhookURLAccount(for: id)
    }

    public var sanitized: WebhookDestination {
        WebhookDestination(
            id: id,
            label: label,
            format: format,
            isEnabled: isEnabled,
            providerKey: providerKey
        )
    }

    public func matches(providerKey rawProviderKey: String) -> Bool {
        guard let filterKey = Self.normalizeProviderKey(providerKey) else {
            return true
        }
        return QuotaParser.canonicalKey(for: rawProviderKey) == filterKey
    }

    public func displayTitle(chinese: Bool = prefersChinese) -> String {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        return format.displayTitle(chinese: chinese)
    }

    private static func normalizeProviderKey(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let canonical = QuotaParser.canonicalKey(for: raw)
        return canonical.isEmpty ? nil : canonical
    }
}

/// Explicit display targeting for the Notch Live Activity HUD.
public enum NotchHUDDisplayTarget: String, Codable, CaseIterable, Equatable, Hashable, Identifiable, Sendable {
    case builtInNotch
    case primaryDisplay
    case activeDisplay

    public var id: String { rawValue }

    public var shortTitle: String {
        shortTitle(chinese: prefersChinese)
    }

    public func shortTitle(chinese: Bool) -> String {
        switch self {
        case .builtInNotch:
            L("Built-in notch", chinese: chinese)
        case .primaryDisplay:
            L("Primary display", chinese: chinese)
        case .activeDisplay:
            L("Active display", chinese: chinese)
        }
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
    public static let minAlertThresholdPercent = 1
    public static let maxAlertThresholdPercent = 99
    public static let maxAlertThresholds = 5
    public static let defaultAlertThresholds = [defaultLowThresholdPercent]
    public static let keepAwakeCooldownPresets = [5, 15, 30]
    public static let defaultKeepAwakeCooldownMinutes = 15
    public static let defaultClaudeHooksPort = 19848
    public static let minClaudeHooksPort = 1024
    public static let maxClaudeHooksPort = 65535
    public static let defaultLocalAPIPort = 19849
    public static let minLocalAPIPort = 1024
    public static let maxLocalAPIPort = 65535

    public var statusBarSourceMode: StatusBarQuotaSourceMode = .pinned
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
    public var alertThresholds: [Int] = QuotaDisplaySettings.defaultAlertThresholds
    public var paceAlertsEnabled: Bool = false
    public var notifyOnReset: Bool = true

    public var lowThresholdPercent: Int {
        get {
            alertThresholds.first ?? Self.defaultLowThresholdPercent
        }
        set {
            alertThresholds = [Self.sanitizeThreshold(newValue)]
        }
    }

    public var notifyOnAuthExpired: Bool = true
    public var refreshInterval: RefreshInterval = .auto
    public var notchHUDEnabled: Bool = false
    public var notchHUDShowOnExternalDisplays: Bool = false
    public var notchHUDDisplayTarget: NotchHUDDisplayTarget = .builtInNotch
    public var notchHUDAutoHideWhenIdle: Bool = false
    public var keepAwakeMode: KeepAwakeMode = .off
    public var keepAwakeCooldownMinutes: Int = QuotaDisplaySettings.defaultKeepAwakeCooldownMinutes
    public var keepAwakePreventDisplaySleep: Bool = false
    public var globalHotkey: GlobalHotkey? = .defaultToggle
    public var providerStatusChecksEnabled: Bool = true
    public var webhookDestinations: [WebhookDestination] = []
    public var claudeHooksEnabled: Bool = false
    public var claudeHooksPort: Int = QuotaDisplaySettings.defaultClaudeHooksPort
    public var notifyOnSessionNeedsInput: Bool = true
    public var notifyOnSessionFinished: Bool = true
    public var notifyOnSessionFailed: Bool = true
    public var paceSchedule: QuotaPaceSchedule = .default
    public var localAPIEnabled: Bool = false
    public var localAPIPort: Int = QuotaDisplaySettings.defaultLocalAPIPort

    public static let `default` = QuotaDisplaySettings()

    public init(
        statusBarSourceMode: StatusBarQuotaSourceMode = .pinned,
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
        alertThresholds: [Int]? = nil,
        paceAlertsEnabled: Bool = false,
        notifyOnReset: Bool = true,
        notifyOnAuthExpired: Bool = true,
        refreshInterval: RefreshInterval = .auto,
        notchHUDEnabled: Bool = false,
        notchHUDShowOnExternalDisplays: Bool = false,
        notchHUDDisplayTarget: NotchHUDDisplayTarget? = nil,
        notchHUDAutoHideWhenIdle: Bool = false,
        keepAwakeMode: KeepAwakeMode = .off,
        keepAwakeCooldownMinutes: Int = QuotaDisplaySettings.defaultKeepAwakeCooldownMinutes,
        keepAwakePreventDisplaySleep: Bool = false,
        globalHotkey: GlobalHotkey? = .defaultToggle,
        providerStatusChecksEnabled: Bool = true,
        webhookDestinations: [WebhookDestination] = [],
        claudeHooksEnabled: Bool = false,
        claudeHooksPort: Int = QuotaDisplaySettings.defaultClaudeHooksPort,
        notifyOnSessionNeedsInput: Bool = true,
        notifyOnSessionFinished: Bool = true,
        notifyOnSessionFailed: Bool = true,
        paceSchedule: QuotaPaceSchedule = .default,
        localAPIEnabled: Bool = false,
        localAPIPort: Int = QuotaDisplaySettings.defaultLocalAPIPort
    ) {
        self.statusBarSourceMode = statusBarSourceMode
        self.statusBarStyle = statusBarStyle
        self.ringStyle = ringStyle
        self.readoutMode = readoutMode
        self.quotaOrientation = quotaOrientation
        self.providerStyles = Self.sanitizeProviderStyles(providerStyles)
        let cleanedHidden = Self.sanitizeKeys(hiddenProviderKeys, limit: nil)
        let hiddenSet = Set(cleanedHidden)
        self.hiddenProviderKeys = cleanedHidden
        self.statusBarProviderKeys = Self.sanitizeKeys(
            statusBarProviderKeys.filter { !hiddenSet.contains(QuotaParser.accountKey(for: $0)) },
            limit: Self.maxStatusBarProviders
        )
        self.todayCardProviderKeys = Self.sanitizeKeys(
            todayCardProviderKeys.filter { !hiddenSet.contains(QuotaParser.accountKey(for: $0)) },
            limit: nil
        )
        self.hasCustomized = hasCustomized
        self.alertsEnabled = alertsEnabled
        if let alertThresholds {
            self.alertThresholds = Self.sanitizeThresholds(alertThresholds)
        } else {
            self.alertThresholds = [Self.sanitizeThreshold(lowThresholdPercent)]
        }
        self.paceAlertsEnabled = paceAlertsEnabled
        self.notifyOnReset = notifyOnReset
        self.notifyOnAuthExpired = notifyOnAuthExpired
        self.refreshInterval = refreshInterval
        self.notchHUDEnabled = notchHUDEnabled
        let resolvedNotchTarget = notchHUDDisplayTarget
            ?? (notchHUDShowOnExternalDisplays ? .primaryDisplay : .builtInNotch)
        self.notchHUDDisplayTarget = resolvedNotchTarget
        self.notchHUDShowOnExternalDisplays = resolvedNotchTarget != .builtInNotch
        self.notchHUDAutoHideWhenIdle = notchHUDAutoHideWhenIdle
        self.keepAwakeMode = keepAwakeMode
        self.keepAwakeCooldownMinutes = Self.sanitizeKeepAwakeCooldown(keepAwakeCooldownMinutes)
        self.keepAwakePreventDisplaySleep = keepAwakePreventDisplaySleep
        self.globalHotkey = globalHotkey?.sanitized
        self.providerStatusChecksEnabled = providerStatusChecksEnabled
        self.webhookDestinations = Self.sanitizeWebhookDestinations(webhookDestinations)
        self.claudeHooksEnabled = claudeHooksEnabled
        self.claudeHooksPort = Self.sanitizeClaudeHooksPort(claudeHooksPort)
        self.notifyOnSessionNeedsInput = notifyOnSessionNeedsInput
        self.notifyOnSessionFinished = notifyOnSessionFinished
        self.notifyOnSessionFailed = notifyOnSessionFailed
        self.paceSchedule = paceSchedule.sanitized
        self.localAPIEnabled = localAPIEnabled
        self.localAPIPort = Self.sanitizeLocalAPIPort(localAPIPort)
    }

    private enum CodingKeys: String, CodingKey {
        case statusBarSourceMode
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
        case alertThresholds
        case paceAlertsEnabled
        case notifyOnReset
        case notifyOnAuthExpired
        case refreshInterval
        case notchHUDEnabled
        case notchHUDShowOnExternalDisplays
        case notchHUDDisplayTarget
        case notchHUDAutoHideWhenIdle
        case keepAwakeMode
        case keepAwakeCooldownMinutes
        case keepAwakePreventDisplaySleep
        case globalHotkey
        case providerStatusChecksEnabled
        case webhookDestinations
        case claudeHooksEnabled
        case claudeHooksPort
        case notifyOnSessionNeedsInput
        case notifyOnSessionFinished
        case notifyOnSessionFailed
        case paceSchedule
        case localAPIEnabled
        case localAPIPort
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        statusBarSourceMode = try container.decodeIfPresent(
            StatusBarQuotaSourceMode.self,
            forKey: .statusBarSourceMode
        ) ?? .pinned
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
            rawBar.filter { !hiddenSet.contains(QuotaParser.accountKey(for: $0)) },
            limit: Self.maxStatusBarProviders
        )
        todayCardProviderKeys = Self.sanitizeKeys(
            rawToday.filter { !hiddenSet.contains(QuotaParser.accountKey(for: $0)) },
            limit: nil
        )
        hasCustomized = try container.decodeIfPresent(Bool.self, forKey: .hasCustomized) ?? false
        alertsEnabled = try container.decodeIfPresent(Bool.self, forKey: .alertsEnabled) ?? false
        alertThresholds = try Self.decodeAlertThresholds(from: container)
        paceAlertsEnabled = try container.decodeIfPresent(Bool.self, forKey: .paceAlertsEnabled) ?? false
        notifyOnReset = try container.decodeIfPresent(Bool.self, forKey: .notifyOnReset) ?? true
        notifyOnAuthExpired = try container.decodeIfPresent(Bool.self, forKey: .notifyOnAuthExpired) ?? true
        refreshInterval = try container.decodeIfPresent(
            RefreshInterval.self,
            forKey: .refreshInterval
        ) ?? .auto
        notchHUDEnabled = try container.decodeIfPresent(Bool.self, forKey: .notchHUDEnabled) ?? false
        let legacyExternal = try container.decodeIfPresent(
            Bool.self,
            forKey: .notchHUDShowOnExternalDisplays
        ) ?? false
        let decodedTarget = try container.decodeIfPresent(
            NotchHUDDisplayTarget.self,
            forKey: .notchHUDDisplayTarget
        ) ?? (legacyExternal ? .primaryDisplay : .builtInNotch)
        notchHUDDisplayTarget = decodedTarget
        notchHUDShowOnExternalDisplays = decodedTarget != .builtInNotch
        notchHUDAutoHideWhenIdle = try container.decodeIfPresent(
            Bool.self,
            forKey: .notchHUDAutoHideWhenIdle
        ) ?? false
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
        let rawWebhooks = try container.decodeIfPresent(
            [WebhookDestination].self,
            forKey: .webhookDestinations
        ) ?? []
        webhookDestinations = Self.sanitizeWebhookDestinations(rawWebhooks)
        claudeHooksEnabled = try container.decodeIfPresent(Bool.self, forKey: .claudeHooksEnabled) ?? false
        claudeHooksPort = try Self.sanitizeClaudeHooksPort(
            container.decodeIfPresent(Int.self, forKey: .claudeHooksPort) ?? Self.defaultClaudeHooksPort
        )
        notifyOnSessionNeedsInput = try container.decodeIfPresent(Bool.self, forKey: .notifyOnSessionNeedsInput) ?? true
        notifyOnSessionFinished = try container.decodeIfPresent(Bool.self, forKey: .notifyOnSessionFinished) ?? true
        notifyOnSessionFailed = try container.decodeIfPresent(Bool.self, forKey: .notifyOnSessionFailed) ?? true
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
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(statusBarSourceMode, forKey: .statusBarSourceMode)
        try container.encode(statusBarStyle, forKey: .statusBarStyle)
        try container.encode(ringStyle, forKey: .ringStyle)
        try container.encode(readoutMode, forKey: .readoutMode)
        try container.encode(quotaOrientation, forKey: .quotaOrientation)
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
        try container.encode(hasCustomized, forKey: .hasCustomized)
        try encodeAlertSettings(to: &container)
        try container.encode(refreshInterval, forKey: .refreshInterval)
        try container.encode(notchHUDEnabled, forKey: .notchHUDEnabled)
        try container.encode(notchHUDDisplayTarget != .builtInNotch, forKey: .notchHUDShowOnExternalDisplays)
        try container.encode(notchHUDDisplayTarget, forKey: .notchHUDDisplayTarget)
        try container.encode(notchHUDAutoHideWhenIdle, forKey: .notchHUDAutoHideWhenIdle)
        try container.encode(keepAwakeMode, forKey: .keepAwakeMode)
        try container.encode(
            Self.sanitizeKeepAwakeCooldown(keepAwakeCooldownMinutes),
            forKey: .keepAwakeCooldownMinutes
        )
        try container.encode(keepAwakePreventDisplaySleep, forKey: .keepAwakePreventDisplaySleep)
        try container.encode(globalHotkey?.sanitized, forKey: .globalHotkey)
        try container.encode(providerStatusChecksEnabled, forKey: .providerStatusChecksEnabled)
        try container.encode(
            Self.sanitizeWebhookDestinations(webhookDestinations),
            forKey: .webhookDestinations
        )
        try encodeClaudeHooks(to: &container)
        try container.encode(paceSchedule.sanitized, forKey: .paceSchedule)
        try container.encode(localAPIEnabled, forKey: .localAPIEnabled)
        try container.encode(Self.sanitizeLocalAPIPort(localAPIPort), forKey: .localAPIPort)
    }

    private func encodeClaudeHooks(to container: inout KeyedEncodingContainer<CodingKeys>) throws {
        try container.encode(claudeHooksEnabled, forKey: .claudeHooksEnabled)
        try container.encode(Self.sanitizeClaudeHooksPort(claudeHooksPort), forKey: .claudeHooksPort)
        try container.encode(notifyOnSessionNeedsInput, forKey: .notifyOnSessionNeedsInput)
        try container.encode(notifyOnSessionFinished, forKey: .notifyOnSessionFinished)
        try container.encode(notifyOnSessionFailed, forKey: .notifyOnSessionFailed)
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

    private static func rankWindowQuotas(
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

    public mutating func setStatusBarSourceMode(_ mode: StatusBarQuotaSourceMode) {
        statusBarSourceMode = mode
    }

    public mutating func setReadoutMode(_ mode: StatusBarReadoutMode) {
        readoutMode = mode
    }

    public mutating func setQuotaOrientation(_ orientation: StatusBarQuotaOrientation) {
        quotaOrientation = orientation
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

    public mutating func setAlertsEnabled(_ enabled: Bool) {
        alertsEnabled = enabled
    }

    public mutating func setLowThresholdPercent(_ percent: Int) {
        alertThresholds = [Self.sanitizeThreshold(percent)]
    }

    public mutating func setAlertThresholds(_ thresholds: [Int]) {
        alertThresholds = Self.sanitizeThresholds(thresholds)
    }

    @discardableResult
    public mutating func toggleAlertThreshold(_ percent: Int) -> Bool {
        guard (Self.minAlertThresholdPercent ... Self.maxAlertThresholdPercent).contains(percent) else {
            return false
        }
        var current = Self.sanitizeThresholds(alertThresholds)
        if let index = current.firstIndex(of: percent) {
            current.remove(at: index)
            alertThresholds = current
            return true
        }
        guard current.count < Self.maxAlertThresholds else { return false }
        current.append(percent)
        alertThresholds = Self.sanitizeThresholds(current)
        return true
    }

    @discardableResult
    public mutating func addAlertThreshold(_ percent: Int) -> Bool {
        guard (Self.minAlertThresholdPercent ... Self.maxAlertThresholdPercent).contains(percent) else {
            return false
        }
        var current = Self.sanitizeThresholds(alertThresholds)
        guard !current.contains(percent), current.count < Self.maxAlertThresholds else { return false }
        current.append(percent)
        alertThresholds = Self.sanitizeThresholds(current)
        return true
    }

    public mutating func removeAlertThreshold(_ percent: Int) {
        alertThresholds = Self.sanitizeThresholds(alertThresholds).filter { $0 != percent }
    }

    public mutating func setPaceAlertsEnabled(_ enabled: Bool) {
        paceAlertsEnabled = enabled
    }

    public mutating func setNotifyOnReset(_ enabled: Bool) {
        notifyOnReset = enabled
    }

    public mutating func setNotifyOnAuthExpired(_ enabled: Bool) {
        notifyOnAuthExpired = enabled
    }

    public mutating func setRefreshInterval(_ interval: RefreshInterval) {
        refreshInterval = interval
    }

    public mutating func setNotchHUDEnabled(_ enabled: Bool) {
        notchHUDEnabled = enabled
    }

    public mutating func setNotchHUDShowOnExternalDisplays(_ enabled: Bool) {
        notchHUDShowOnExternalDisplays = enabled
        if enabled {
            if notchHUDDisplayTarget == .builtInNotch {
                notchHUDDisplayTarget = .primaryDisplay
            }
        } else {
            notchHUDDisplayTarget = .builtInNotch
        }
    }

    public mutating func setNotchHUDDisplayTarget(_ target: NotchHUDDisplayTarget) {
        notchHUDDisplayTarget = target
        notchHUDShowOnExternalDisplays = target != .builtInNotch
    }

    public mutating func setNotchHUDAutoHideWhenIdle(_ enabled: Bool) {
        notchHUDAutoHideWhenIdle = enabled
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

    public mutating func upsertWebhookDestination(_ destination: WebhookDestination) {
        let cleaned = destination.sanitized
        if let index = webhookDestinations.firstIndex(where: { $0.id == cleaned.id }) {
            webhookDestinations[index] = cleaned
        } else {
            webhookDestinations.append(cleaned)
        }
    }

    public mutating func removeWebhookDestination(id: UUID) {
        webhookDestinations.removeAll { $0.id == id }
    }

    public mutating func setWebhookDestinationEnabled(_ enabled: Bool, id: UUID) {
        guard let index = webhookDestinations.firstIndex(where: { $0.id == id }) else { return }
        webhookDestinations[index].isEnabled = enabled
    }

    public mutating func setClaudeHooksEnabled(_ enabled: Bool) {
        claudeHooksEnabled = enabled
    }

    public mutating func setClaudeHooksPort(_ port: Int) {
        claudeHooksPort = Self.sanitizeClaudeHooksPort(port)
    }

    public mutating func setNotifyOnSessionNeedsInput(_ enabled: Bool) {
        notifyOnSessionNeedsInput = enabled
    }

    public mutating func setNotifyOnSessionFinished(_ enabled: Bool) {
        notifyOnSessionFinished = enabled
    }

    public mutating func setNotifyOnSessionFailed(_ enabled: Bool) {
        notifyOnSessionFailed = enabled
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

    public var sanitized: QuotaDisplaySettings {
        QuotaDisplaySettings(
            statusBarSourceMode: statusBarSourceMode,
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
            alertThresholds: alertThresholds,
            paceAlertsEnabled: paceAlertsEnabled,
            notifyOnReset: notifyOnReset,
            notifyOnAuthExpired: notifyOnAuthExpired,
            refreshInterval: refreshInterval,
            notchHUDEnabled: notchHUDEnabled,
            notchHUDShowOnExternalDisplays: notchHUDDisplayTarget != .builtInNotch,
            notchHUDDisplayTarget: notchHUDDisplayTarget,
            notchHUDAutoHideWhenIdle: notchHUDAutoHideWhenIdle,
            keepAwakeMode: keepAwakeMode,
            keepAwakeCooldownMinutes: keepAwakeCooldownMinutes,
            keepAwakePreventDisplaySleep: keepAwakePreventDisplaySleep,
            globalHotkey: globalHotkey?.sanitized,
            providerStatusChecksEnabled: providerStatusChecksEnabled,
            webhookDestinations: webhookDestinations,
            claudeHooksEnabled: claudeHooksEnabled,
            claudeHooksPort: claudeHooksPort,
            notifyOnSessionNeedsInput: notifyOnSessionNeedsInput,
            notifyOnSessionFinished: notifyOnSessionFinished,
            notifyOnSessionFailed: notifyOnSessionFailed,
            paceSchedule: paceSchedule.sanitized,
            localAPIEnabled: localAPIEnabled,
            localAPIPort: localAPIPort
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

    public static func sanitizeThreshold(_ value: Int) -> Int {
        (minAlertThresholdPercent ... maxAlertThresholdPercent).contains(value)
            ? value
            : defaultLowThresholdPercent
    }

    public static func sanitizeThresholds(_ values: [Int]) -> [Int] {
        let valid = values.filter { (minAlertThresholdPercent ... maxAlertThresholdPercent).contains($0) }
        return Array(Set(valid).sorted(by: >).prefix(maxAlertThresholds))
    }

    private func encodeAlertSettings(
        to container: inout KeyedEncodingContainer<CodingKeys>
    ) throws {
        try container.encode(alertsEnabled, forKey: .alertsEnabled)
        let cleanedThresholds = Self.sanitizeThresholds(alertThresholds)
        try container.encode(cleanedThresholds, forKey: .alertThresholds)
        try container.encode(
            cleanedThresholds.first ?? Self.defaultLowThresholdPercent,
            forKey: .lowThresholdPercent
        )
        try container.encode(paceAlertsEnabled, forKey: .paceAlertsEnabled)
        try container.encode(notifyOnReset, forKey: .notifyOnReset)
        try container.encode(notifyOnAuthExpired, forKey: .notifyOnAuthExpired)
    }

    private static func decodeAlertThresholds(
        from container: KeyedDecodingContainer<CodingKeys>
    ) throws -> [Int] {
        if let rawThresholds = try container.decodeIfPresent([Int].self, forKey: .alertThresholds) {
            return sanitizeThresholds(rawThresholds)
        }
        let rawThreshold = try container.decodeIfPresent(
            Int.self,
            forKey: .lowThresholdPercent
        ) ?? defaultLowThresholdPercent
        return [sanitizeThreshold(rawThreshold)]
    }

    public static func sanitizeKeepAwakeCooldown(_ value: Int) -> Int {
        keepAwakeCooldownPresets.contains(value) ? value : defaultKeepAwakeCooldownMinutes
    }

    public static func sanitizeClaudeHooksPort(_ value: Int) -> Int {
        (minClaudeHooksPort ... maxClaudeHooksPort).contains(value) ? value : defaultClaudeHooksPort
    }

    public static func sanitizeLocalAPIPort(_ value: Int) -> Int {
        (minLocalAPIPort ... maxLocalAPIPort).contains(value) ? value : defaultLocalAPIPort
    }

    public static func parseLocalAPIPort(_ raw: String) -> Int? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let isASCIIDigits = !trimmed.isEmpty && trimmed.allSatisfy { $0.isASCII && $0.isNumber }
        guard isASCIIDigits, let parsed = Int(trimmed) else { return nil }
        return (minLocalAPIPort ... maxLocalAPIPort).contains(parsed) ? parsed : nil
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

    private static func sanitizeWebhookDestinations(_ raw: [WebhookDestination]) -> [WebhookDestination] {
        var seen = Set<UUID>()
        var result: [WebhookDestination] = []
        for item in raw {
            let cleaned = item.sanitized
            guard seen.insert(cleaned.id).inserted else { continue }
            result.append(cleaned)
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
