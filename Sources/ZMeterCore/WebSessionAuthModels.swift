import Foundation

/// Authentication mode selectable per provider in Settings.
public enum ProviderAuthMode: String, Codable, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case apiKey = "api_key"
    case sessionKey = "session_key"
    case browserOAuth = "browser_oauth"

    public var id: String { rawValue }

    public func displayLabel(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .apiKey:
            L("API Key", chinese: chinese)
        case .sessionKey:
            L("Session Key", chinese: chinese)
        case .browserOAuth:
            L("Browser OAuth", chinese: chinese)
        }
    }

    /// Built-in web subscription providers that support manual session key entry with parsed quota adapters.
    public static let sessionKeySupportedProviders: Set<String> = [
        "claude",
        "codex",
        "cursor"
    ]

    /// Built-in web subscription providers that support system-browser OAuth sign-in.
    public static let browserOAuthSupportedProviders: Set<String> = [
        "claude",
        "codex"
    ]

    public static func supportedModes(for rawProviderKey: String) -> [ProviderAuthMode] {
        let key = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        var modes: [ProviderAuthMode] = [.apiKey]
        if sessionKeySupportedProviders.contains(key) {
            modes.append(.sessionKey)
        }
        if browserOAuthSupportedProviders.contains(key) {
            modes.append(.browserOAuth)
        }
        return modes
    }

    public static func supportsSessionKey(for rawProviderKey: String) -> Bool {
        let key = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        return sessionKeySupportedProviders.contains(key)
    }

    public static func supportsBrowserOAuth(for rawProviderKey: String) -> Bool {
        let key = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        return browserOAuthSupportedProviders.contains(key)
    }

    public static func defaultMode(for source: APIKeySource, providerKey: String) -> ProviderAuthMode {
        let key = ProviderCatalog.normalizeProviderKey(providerKey)
        let supported = supportedModes(for: key)
        switch source {
        case .oauthToken where supported.contains(.browserOAuth):
            return .browserOAuth
        case .sessionKey where supported.contains(.sessionKey):
            return .sessionKey
        case .localConfig where key == "cursor" && supported.contains(.sessionKey):
            return .sessionKey
        default:
            return .apiKey
        }
    }
}

/// JSON payload persisted in macOS Keychain for system-browser OAuth tokens.
public struct OAuthTokenPayload: Codable, Equatable, Sendable {
    public let accessToken: String
    public let refreshToken: String?
    public let expiresAt: Date?
    public let tokenType: String
    public let scope: String?
    public let organizationID: String?

    public init(
        accessToken: String,
        refreshToken: String? = nil,
        expiresAt: Date? = nil,
        tokenType: String = "Bearer",
        scope: String? = nil,
        organizationID: String? = nil
    ) {
        self.accessToken = accessToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedRefresh = refreshToken?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.refreshToken = (trimmedRefresh?.isEmpty == false) ? trimmedRefresh : nil
        self.expiresAt = expiresAt
        let trimmedType = tokenType.trimmingCharacters(in: .whitespacesAndNewlines)
        self.tokenType = trimmedType.isEmpty ? "Bearer" : trimmedType
        let trimmedScope = scope?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.scope = (trimmedScope?.isEmpty == false) ? trimmedScope : nil
        let trimmedOrg = organizationID?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.organizationID = (trimmedOrg?.isEmpty == false) ? trimmedOrg : nil
    }

    public func isExpired(at now: Date = Date(), leeway: TimeInterval = 60) -> Bool {
        guard let expiresAt else { return false }
        return now.addingTimeInterval(max(0, leeway)) >= expiresAt
    }

    public func encodedJSONString() -> String? {
        guard !accessToken.isEmpty else { return nil }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self) else { return nil }
        return String(bytes: data, encoding: .utf8)
    }

    public static func decode(from rawString: String) -> OAuthTokenPayload? {
        let trimmed = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let payload = try? decoder.decode(OAuthTokenPayload.self, from: data),
              !payload.accessToken.isEmpty else { return nil }
        return payload
    }

    /// Registers access and refresh token secrets with `ZMeterLogger` so logs never leak them.
    public func registerSensitiveValues(accountPrefix: String) {
        ZMeterLogger.registerSensitiveValue(accessToken, forKey: "\(accountPrefix).access")
        ZMeterLogger.registerSensitiveValue(refreshToken, forKey: "\(accountPrefix).refresh")
    }

    public static func clearRegisteredSensitiveValues(accountPrefix: String) {
        ZMeterLogger.registerSensitiveValue(nil, forKey: "\(accountPrefix).access")
        ZMeterLogger.registerSensitiveValue(nil, forKey: "\(accountPrefix).refresh")
    }
}

/// Per-kind macOS Keychain credential presence for a single provider.
public struct ProviderKeychainPresence: Equatable, Sendable {
    public let hasAPIKey: Bool
    public let hasSessionKey: Bool
    public let hasOAuthToken: Bool

    public var hasAny: Bool { hasAPIKey || hasSessionKey || hasOAuthToken }

    public init(hasAPIKey: Bool = false, hasSessionKey: Bool = false, hasOAuthToken: Bool = false) {
        self.hasAPIKey = hasAPIKey
        self.hasSessionKey = hasSessionKey
        self.hasOAuthToken = hasOAuthToken
    }
}

/// Active web-session credential resolved from macOS Keychain or local editor state.
public enum WebSessionCredential: Equatable, Sendable {
    case sessionKey(String)
    case oauthToken(OAuthTokenPayload)
    case localToken(String)

    public var source: APIKeySource {
        switch self {
        case .sessionKey: .sessionKey
        case .oauthToken: .oauthToken
        case .localToken: .localConfig
        }
    }
}

public extension APIKeyStoring {
    func readSessionKey(forProvider providerKey: String) -> String? {
        let account = KeychainStore.providerSessionAccount(for: providerKey)
        guard let raw = readKey(account: account) else { return nil }
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    @discardableResult
    func saveSessionKey(_ value: String, forProvider providerKey: String) -> Bool {
        let cleaned = value
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return false }
        let account = KeychainStore.providerSessionAccount(for: providerKey)
        let saved = saveKey(cleaned, account: account)
        if saved {
            ZMeterLogger.registerSensitiveValue(cleaned, forKey: account)
        }
        return saved
    }

    @discardableResult
    func deleteSessionKey(forProvider providerKey: String) -> Bool {
        let account = KeychainStore.providerSessionAccount(for: providerKey)
        let deleted = deleteKey(account: account)
        if deleted {
            ZMeterLogger.registerSensitiveValue(nil, forKey: account)
            ZMeterLogger.registerSensitiveValue(nil, forKey: "\(account).cookie")
        }
        return deleted
    }

    func readOAuthToken(forProvider providerKey: String) -> OAuthTokenPayload? {
        let account = KeychainStore.providerOAuthAccount(for: providerKey)
        guard let raw = readKey(account: account),
              let payload = OAuthTokenPayload.decode(from: raw) else { return nil }
        payload.registerSensitiveValues(accountPrefix: account)
        return payload
    }

    @discardableResult
    func saveOAuthToken(_ payload: OAuthTokenPayload, forProvider providerKey: String) -> Bool {
        guard let encoded = payload.encodedJSONString() else { return false }
        let account = KeychainStore.providerOAuthAccount(for: providerKey)
        let saved = saveKey(encoded, account: account)
        if saved {
            payload.registerSensitiveValues(accountPrefix: account)
        }
        return saved
    }

    @discardableResult
    func deleteOAuthToken(forProvider providerKey: String) -> Bool {
        let account = KeychainStore.providerOAuthAccount(for: providerKey)
        let deleted = deleteKey(account: account)
        if deleted {
            OAuthTokenPayload.clearRegisteredSensitiveValues(accountPrefix: account)
        }
        return deleted
    }
}
