import Foundation

/// Quick-fill presets for common custom API gateway balance/quota JSON schemas.
public enum CustomProviderEndpointPreset: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case openRouterCredits
    case openAIUsage
    case anthropicAdmin
    case liteLLMKeyInfo
    case custom

    public var id: String { rawValue }

    public func displayTitle(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .openRouterCredits: L("OpenRouter / Credits JSON", chinese: chinese)
        case .openAIUsage: L("OpenAI / Usage & Billing", chinese: chinese)
        case .anthropicAdmin: L("Anthropic / Admin Limits", chinese: chinese)
        case .liteLLMKeyInfo: L("LiteLLM / Key Info", chinese: chinese)
        case .custom: L("Custom JSON Path", chinese: chinese)
        }
    }

    public var defaultAuthHeaderName: String {
        switch self {
        case .anthropicAdmin:
            "X-API-Key"
        case .openRouterCredits, .openAIUsage, .liteLLMKeyInfo, .custom:
            CustomProviderEndpointConfig.defaultAuthHeaderName
        }
    }

    public var defaultAuthHeaderPrefix: String {
        switch self {
        case .anthropicAdmin:
            ""
        case .openRouterCredits, .openAIUsage, .liteLLMKeyInfo, .custom:
            CustomProviderEndpointConfig.defaultAuthHeaderPrefix
        }
    }

    public var defaultRemainingPath: String {
        switch self {
        case .openRouterCredits: "data.remaining_usd"
        case .openAIUsage: ""
        case .anthropicAdmin: "data.remaining_usd"
        case .liteLLMKeyInfo: ""
        case .custom: ""
        }
    }

    public var defaultLimitPath: String {
        switch self {
        case .openRouterCredits: "data.limit_usd"
        case .openAIUsage: "hard_limit_usd"
        case .anthropicAdmin: "data.limit_usd"
        case .liteLLMKeyInfo: "info.max_budget"
        case .custom: ""
        }
    }

    public var defaultUsedPath: String {
        switch self {
        case .openRouterCredits: ""
        case .openAIUsage: "total_usage"
        case .anthropicAdmin: "data.used_usd"
        case .liteLLMKeyInfo: "info.spend"
        case .custom: ""
        }
    }

    public var defaultCurrencyCode: String {
        "USD"
    }

    public static func matching(for config: CustomProviderEndpointConfig) -> CustomProviderEndpointPreset {
        for preset in allCases where preset != .custom {
            let matchesHeader = config.authHeaderName
                .caseInsensitiveCompare(preset.defaultAuthHeaderName) == .orderedSame
            let matchesPrefix = config.authHeaderPrefix == preset.defaultAuthHeaderPrefix
            let matchesRemaining = (config.remainingPath ?? "") == preset.defaultRemainingPath
            let matchesLimit = (config.limitPath ?? "") == preset.defaultLimitPath
            let matchesUsed = (config.usedPath ?? "") == preset.defaultUsedPath
            if matchesHeader, matchesPrefix, matchesRemaining, matchesLimit, matchesUsed {
                return preset
            }
        }
        return .custom
    }
}

/// Declarative HTTPS JSON endpoint and dot-path mapping configuration for a custom provider.
/// Never stores API keys or credentials (those live strictly in macOS Keychain).
public struct CustomProviderEndpointConfig: Codable, Equatable, Hashable, Sendable {
    public static let defaultAuthHeaderName = "Authorization"
    public static let defaultAuthHeaderPrefix = "Bearer"
    public static let defaultCurrencyCode = "USD"

    public var urlString: String
    public var authHeaderName: String
    public var authHeaderPrefix: String
    public var remainingPath: String?
    public var limitPath: String?
    public var usedPath: String?
    public var currencyCode: String?
    public var currencyPath: String?
    public var allowLoopbackHTTP: Bool

    public init(
        urlString: String,
        authHeaderName: String = CustomProviderEndpointConfig.defaultAuthHeaderName,
        authHeaderPrefix: String = CustomProviderEndpointConfig.defaultAuthHeaderPrefix,
        remainingPath: String? = nil,
        limitPath: String? = nil,
        usedPath: String? = nil,
        currencyCode: String? = CustomProviderEndpointConfig.defaultCurrencyCode,
        currencyPath: String? = nil,
        allowLoopbackHTTP: Bool = false
    ) {
        self.urlString = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedHeader = Self.sanitizeHeaderName(authHeaderName)
        self.authHeaderName = cleanedHeader.isEmpty ? Self.defaultAuthHeaderName : cleanedHeader
        self.authHeaderPrefix = Self.sanitizeHeaderPrefix(authHeaderPrefix)
        self.remainingPath = Self.trimmedNonEmpty(remainingPath)
        self.limitPath = Self.trimmedNonEmpty(limitPath)
        self.usedPath = Self.trimmedNonEmpty(usedPath)
        self.currencyCode = Self.sanitizeCurrencyCode(currencyCode)
        self.currencyPath = Self.trimmedNonEmpty(currencyPath)
        self.allowLoopbackHTTP = allowLoopbackHTTP
    }

    private enum CodingKeys: String, CodingKey {
        case urlString
        case authHeaderName
        case authHeaderPrefix
        case remainingPath
        case limitPath
        case usedPath
        case currencyCode
        case currencyPath
        case allowLoopbackHTTP
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawURL = try container.decodeIfPresent(String.self, forKey: .urlString) ?? ""
        let rawHeader = try container.decodeIfPresent(String.self, forKey: .authHeaderName)
            ?? Self.defaultAuthHeaderName
        let rawPrefix = try container.decodeIfPresent(String.self, forKey: .authHeaderPrefix)
            ?? Self.defaultAuthHeaderPrefix
        let rawRemaining = try container.decodeIfPresent(String.self, forKey: .remainingPath)
        let rawLimit = try container.decodeIfPresent(String.self, forKey: .limitPath)
        let rawUsed = try container.decodeIfPresent(String.self, forKey: .usedPath)
        let rawCurrency = try container.decodeIfPresent(String.self, forKey: .currencyCode)
        let rawCurrencyPath = try container.decodeIfPresent(String.self, forKey: .currencyPath)
        let rawAllowLoopback = try container.decodeIfPresent(Bool.self, forKey: .allowLoopbackHTTP) ?? false
        self.init(
            urlString: rawURL,
            authHeaderName: rawHeader,
            authHeaderPrefix: rawPrefix,
            remainingPath: rawRemaining,
            limitPath: rawLimit,
            usedPath: rawUsed,
            currencyCode: rawCurrency,
            currencyPath: rawCurrencyPath,
            allowLoopbackHTTP: rawAllowLoopback
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(urlString, forKey: .urlString)
        try container.encode(authHeaderName, forKey: .authHeaderName)
        try container.encode(authHeaderPrefix, forKey: .authHeaderPrefix)
        try container.encodeIfPresent(remainingPath, forKey: .remainingPath)
        try container.encodeIfPresent(limitPath, forKey: .limitPath)
        try container.encodeIfPresent(usedPath, forKey: .usedPath)
        try container.encodeIfPresent(currencyCode, forKey: .currencyCode)
        try container.encodeIfPresent(currencyPath, forKey: .currencyPath)
        if allowLoopbackHTTP {
            try container.encode(true, forKey: .allowLoopbackHTTP)
        }
    }

    public var resolvedURL: URL? {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return URL(string: trimmed)
    }

    public var hasAnyValuePath: Bool {
        remainingPath != nil || limitPath != nil || usedPath != nil
    }

    public var isConfigured: Bool {
        !urlString.isEmpty && hasAnyValuePath
    }

    public var sanitized: CustomProviderEndpointConfig? {
        let clean = CustomProviderEndpointConfig(
            urlString: urlString,
            authHeaderName: authHeaderName,
            authHeaderPrefix: authHeaderPrefix,
            remainingPath: remainingPath,
            limitPath: limitPath,
            usedPath: usedPath,
            currencyCode: currencyCode,
            currencyPath: currencyPath,
            allowLoopbackHTTP: allowLoopbackHTTP
        )
        guard !clean.urlString.isEmpty else { return nil }
        return clean
    }

    public func authorizationHeaderValue(for apiKey: String) -> String {
        let trimmedPrefix = Self.sanitizeHeaderPrefix(authHeaderPrefix)
        return trimmedPrefix.isEmpty ? apiKey : "\(trimmedPrefix) \(apiKey)"
    }

    public static func sanitizeHeaderName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        guard trimmed.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
            return ""
        }
        return trimmed
    }

    public static func sanitizeHeaderPrefix(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains("\r"),
              !trimmed.contains("\n") else { return "" }
        return trimmed
    }

    private static func trimmedNonEmpty(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func sanitizeCurrencyCode(_ raw: String?) -> String? {
        guard let trimmed = trimmedNonEmpty(raw) else { return nil }
        let upper = trimmed.uppercased()
        if upper == "TOKENS" {
            return "TOKENS"
        }
        return String(upper.prefix(12))
    }
}

/// User-defined provider entry persisted in `QuotaDisplaySettings` (credentials live strictly in Keychain).
public struct CustomProviderEntry: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String { key }
    public let key: String
    public var displayName: String
    public var endpoint: CustomProviderEndpointConfig?
    public var environmentVariable: String?

    public init(
        key: String,
        displayName: String,
        endpoint: CustomProviderEndpointConfig? = nil,
        environmentVariable: String? = nil
    ) {
        let trimmedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedKey = ProviderCatalog.normalizeProviderKey(key)
        self.key = normalizedKey.isEmpty ? ProviderCatalog.slugKey(for: trimmedName, existingKeys: []) : normalizedKey
        self.displayName = trimmedName.isEmpty ? self.key : trimmedName
        self.endpoint = endpoint?.sanitized
        self.environmentVariable = ProviderEnvironmentVariableValidator.sanitize(environmentVariable)
    }

    private enum CodingKeys: String, CodingKey {
        case key
        case displayName
        case endpoint
        case environmentVariable
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawKey = try container.decode(String.self, forKey: .key)
        let rawDisplayName = try container.decode(String.self, forKey: .displayName)
        let rawEndpoint = try container.decodeIfPresent(CustomProviderEndpointConfig.self, forKey: .endpoint)
        let rawEnvVar = try container.decodeIfPresent(String.self, forKey: .environmentVariable)
        self.init(
            key: rawKey,
            displayName: rawDisplayName,
            endpoint: rawEndpoint,
            environmentVariable: rawEnvVar
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(key, forKey: .key)
        try container.encode(displayName, forKey: .displayName)
        try container.encodeIfPresent(endpoint?.sanitized, forKey: .endpoint)
        try container.encodeIfPresent(
            ProviderEnvironmentVariableValidator.sanitize(environmentVariable),
            forKey: .environmentVariable
        )
    }

    public var hasConfiguredEndpoint: Bool {
        endpoint?.isConfigured == true
    }

    public var sanitized: CustomProviderEntry? {
        let trimmedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedKey = ProviderCatalog.normalizeProviderKey(key)
        guard !normalizedKey.isEmpty,
              !trimmedName.isEmpty,
              !ProviderCatalog.isReservedProviderKey(normalizedKey) else { return nil }
        return CustomProviderEntry(
            key: normalizedKey,
            displayName: trimmedName,
            endpoint: endpoint?.sanitized,
            environmentVariable: environmentVariable
        )
    }
}
