import Foundation

/// Semantic status levels that support custom color overrides.
public enum StatusColorLevel: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case positive
    case warning
    case critical
}

/// Normalized sRGB `[0, 1]` color channel components parsed from a `#RRGGBB` hex string.
public struct StatusColorRGBComponents: Equatable, Hashable, Sendable {
    public let red: Double
    public let green: Double
    public let blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }
}

/// Optional per-level `#RRGGBB` hex color overrides for quota status indicators.
public struct StatusColorOverrides: Codable, Equatable, Hashable, Sendable {
    public var positive: String?
    public var warning: String?
    public var critical: String?

    public static let empty = StatusColorOverrides()

    public var isEmpty: Bool {
        positive == nil && warning == nil && critical == nil
    }

    public init(
        positive: String? = nil,
        warning: String? = nil,
        critical: String? = nil
    ) {
        self.positive = Self.normalizeHex(positive)
        self.warning = Self.normalizeHex(warning)
        self.critical = Self.normalizeHex(critical)
    }

    private enum CodingKeys: String, CodingKey {
        case positive
        case warning
        case critical
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawPositive = try? container.decodeIfPresent(String.self, forKey: .positive)
        let rawWarning = try? container.decodeIfPresent(String.self, forKey: .warning)
        let rawCritical = try? container.decodeIfPresent(String.self, forKey: .critical)
        positive = Self.normalizeHex(rawPositive)
        warning = Self.normalizeHex(rawWarning)
        critical = Self.normalizeHex(rawCritical)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(Self.normalizeHex(positive), forKey: .positive)
        try container.encodeIfPresent(Self.normalizeHex(warning), forKey: .warning)
        try container.encodeIfPresent(Self.normalizeHex(critical), forKey: .critical)
    }

    public var sanitized: StatusColorOverrides {
        StatusColorOverrides(
            positive: positive,
            warning: warning,
            critical: critical
        )
    }

    public func hex(for level: StatusColorLevel) -> String? {
        switch level {
        case .positive: Self.normalizeHex(positive)
        case .warning: Self.normalizeHex(warning)
        case .critical: Self.normalizeHex(critical)
        }
    }

    public mutating func setHex(_ rawHex: String?, for level: StatusColorLevel) {
        let normalized = Self.normalizeHex(rawHex)
        switch level {
        case .positive: positive = normalized
        case .warning: warning = normalized
        case .critical: critical = normalized
        }
    }

    /// Normalizes a 6-digit RGB hex string (with or without a leading `#`) into
    /// uppercase `#RRGGBB`. Returns `nil` for malformed or non-6-digit inputs.
    public static func normalizeHex(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let body = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        guard body.utf8.count == 6 else { return nil }
        for scalar in body.unicodeScalars {
            let value = scalar.value
            let isHexDigit = (value >= 0x30 && value <= 0x39)
                || (value >= 0x41 && value <= 0x46)
                || (value >= 0x61 && value <= 0x66)
            guard isHexDigit else { return nil }
        }
        return "#" + body.uppercased()
    }

    /// Parses a valid 6-digit hex color string into normalized sRGB `[0, 1]` components.
    public static func parseRGBComponents(_ raw: String?) -> StatusColorRGBComponents? {
        guard let normalized = normalizeHex(raw) else { return nil }
        let hexDigits = normalized.dropFirst()
        guard let rgb = UInt32(hexDigits, radix: 16) else { return nil }
        let red = Double((rgb >> 16) & 0xFF) / 255.0
        let green = Double((rgb >> 8) & 0xFF) / 255.0
        let blue = Double(rgb & 0xFF) / 255.0
        return StatusColorRGBComponents(red: red, green: green, blue: blue)
    }
}

public extension QuotaDisplaySettings {
    mutating func setHighContrastStatusColors(_ enabled: Bool) {
        highContrastStatusColors = enabled
    }

    mutating func setStatusColorOverride(_ hex: String?, for level: StatusColorLevel) {
        statusColorOverrides.setHex(hex, for: level)
    }

    mutating func resetStatusColorOverrides() {
        statusColorOverrides = .empty
    }
}

extension QuotaDisplaySettings {
    struct DecodedAuxiliarySettings {
        let customProviderEnvVars: [String: String]
        let preferredCurrency: PreferredCurrency
        let localRuntimeSettings: LocalRuntimeSettings
        let hidePersonalInfo: Bool
        let disableKeychainAccess: Bool
        let networkProxyURL: String?
        let highContrastStatusColors: Bool
        let statusColorOverrides: StatusColorOverrides
        let claudeOrganizationID: String?
        let readoutLayout: StatusBarReadoutLayout?
        let providerReadoutLayouts: [String: StatusBarReadoutLayout]
    }

    mutating func applyAuxiliarySettings(_ auxiliary: DecodedAuxiliarySettings) {
        customProviderEnvVars = auxiliary.customProviderEnvVars
        preferredCurrency = auxiliary.preferredCurrency
        localRuntimeSettings = auxiliary.localRuntimeSettings
        hidePersonalInfo = auxiliary.hidePersonalInfo
        disableKeychainAccess = auxiliary.disableKeychainAccess
        networkProxyURL = auxiliary.networkProxyURL
        highContrastStatusColors = auxiliary.highContrastStatusColors
        statusColorOverrides = auxiliary.statusColorOverrides
        claudeOrganizationID = auxiliary.claudeOrganizationID
        readoutLayout = auxiliary.readoutLayout
        providerReadoutLayouts = auxiliary.providerReadoutLayouts
    }

    static func decodeAuxiliarySettings(
        from container: KeyedDecodingContainer<CodingKeys>,
        customProviders: [CustomProviderEntry]
    ) -> DecodedAuxiliarySettings {
        let rawCustomEnvVars = (try? container.decodeIfPresent(
            [String: String].self,
            forKey: .customProviderEnvVars
        )) ?? [:]
        let customProviderEnvVars = Self.sanitizeCustomProviderEnvVars(
            rawCustomEnvVars,
            customProviders: customProviders
        )
        let preferredCurrency = (try? container.decodeIfPresent(
            PreferredCurrency.self,
            forKey: .preferredCurrency
        )) ?? .auto
        let localRuntimeSettings = (try? container.decodeIfPresent(
            LocalRuntimeSettings.self,
            forKey: .localRuntimeSettings
        ))?.sanitized ?? .default
        let hidePersonalInfo = (try? container.decodeIfPresent(Bool.self, forKey: .hidePersonalInfo)) ?? false
        let disableKeychainAccess = (try? container.decodeIfPresent(Bool.self, forKey: .disableKeychainAccess)) ?? false
        let networkProxyURL = NetworkProxyConfiguration.sanitize(
            (try? container.decodeIfPresent(String.self, forKey: .networkProxyURL)) ?? nil
        )
        let highContrastStatusColors = (try? container.decodeIfPresent(
            Bool.self,
            forKey: .highContrastStatusColors
        )) ?? false
        let statusColorOverrides = (try? container.decodeIfPresent(
            StatusColorOverrides.self,
            forKey: .statusColorOverrides
        ))?.sanitized ?? .empty
        let claudeOrganizationID = Self.sanitizeClaudeOrganizationID(
            (try? container.decodeIfPresent(String.self, forKey: .claudeOrganizationID)) ?? nil
        )
        let layouts = decodeReadoutLayouts(from: container)
        return DecodedAuxiliarySettings(
            customProviderEnvVars: customProviderEnvVars,
            preferredCurrency: preferredCurrency,
            localRuntimeSettings: localRuntimeSettings,
            hidePersonalInfo: hidePersonalInfo,
            disableKeychainAccess: disableKeychainAccess,
            networkProxyURL: networkProxyURL,
            highContrastStatusColors: highContrastStatusColors,
            statusColorOverrides: statusColorOverrides,
            claudeOrganizationID: claudeOrganizationID,
            readoutLayout: layouts.global,
            providerReadoutLayouts: layouts.perProvider
        )
    }

    private static func decodeReadoutLayouts(
        from container: KeyedDecodingContainer<CodingKeys>
    ) -> (global: StatusBarReadoutLayout?, perProvider: [String: StatusBarReadoutLayout]) {
        let global = (try? container.decodeIfPresent(
            StatusBarReadoutLayout.self,
            forKey: .readoutLayout
        ))?.sanitized
        let rawProviders = (try? container.decodeIfPresent(
            [String: StatusBarReadoutLayout].self,
            forKey: .providerReadoutLayouts
        )) ?? [:]
        return (global, Self.sanitizeProviderReadoutLayouts(rawProviders))
    }

    func encodePrivacyAndStatusColors(to container: inout KeyedEncodingContainer<CodingKeys>) throws {
        try container.encode(hidePersonalInfo, forKey: .hidePersonalInfo)
        try container.encode(disableKeychainAccess, forKey: .disableKeychainAccess)
        try container.encodeIfPresent(NetworkProxyConfiguration.sanitize(networkProxyURL), forKey: .networkProxyURL)
        try container.encode(highContrastStatusColors, forKey: .highContrastStatusColors)
        let sanitizedOverrides = statusColorOverrides.sanitized
        if !sanitizedOverrides.isEmpty {
            try container.encode(sanitizedOverrides, forKey: .statusColorOverrides)
        }
        try container.encodeIfPresent(
            Self.sanitizeClaudeOrganizationID(claudeOrganizationID),
            forKey: .claudeOrganizationID
        )
        if let sanitizedLayout = readoutLayout?.sanitized {
            try container.encode(sanitizedLayout, forKey: .readoutLayout)
        }
        let sanitizedProviderLayouts = Self.sanitizeProviderReadoutLayouts(providerReadoutLayouts)
        if !sanitizedProviderLayouts.isEmpty {
            try container.encode(sanitizedProviderLayouts, forKey: .providerReadoutLayouts)
        }
    }

    func encodeSpendCaps(to container: inout KeyedEncodingContainer<CodingKeys>) throws {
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
}
