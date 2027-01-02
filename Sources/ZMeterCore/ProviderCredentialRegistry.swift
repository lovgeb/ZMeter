import Foundation

/// Metadata describing how a built-in provider stores and resolves its API credential.
public struct ProviderCredentialDescriptor: Identifiable, Equatable, Sendable {
    public var id: String { canonicalKey }
    public let canonicalKey: String
    public let keychainAccount: String
    public let environmentVariables: [String]
    public let supportsLocalZCodeConfig: Bool
    public let supportsLocalGHCLI: Bool
    public let supportsLocalCursorState: Bool
    public let supportsLocalKiroState: Bool

    public init(
        canonicalKey: String,
        keychainAccount: String,
        environmentVariables: [String],
        supportsLocalZCodeConfig: Bool = false,
        supportsLocalGHCLI: Bool = false,
        supportsLocalCursorState: Bool = false,
        supportsLocalKiroState: Bool = false
    ) {
        self.canonicalKey = canonicalKey
        self.keychainAccount = keychainAccount
        self.environmentVariables = environmentVariables
        self.supportsLocalZCodeConfig = supportsLocalZCodeConfig
        self.supportsLocalGHCLI = supportsLocalGHCLI
        self.supportsLocalCursorState = supportsLocalCursorState
        self.supportsLocalKiroState = supportsLocalKiroState
    }

    public var sessionKeychainAccount: String {
        KeychainStore.providerSessionAccount(for: canonicalKey)
    }

    public func displayName(chinese: Bool = prefersChinese) -> String {
        if canonicalKey == "z.ai" {
            return L("Z.ai / Zhipu GLM", chinese: chinese)
        }
        if canonicalKey == "kiro" {
            return "Kiro"
        }
        if canonicalKey == "warp" {
            return "Warp"
        }
        return QuotaParser.displayName(forProvider: canonicalKey)
    }

    public func inputPlaceholder(chinese: Bool = prefersChinese) -> String {
        if canonicalKey == "z.ai" {
            return L("Enter GLM or Z.ai API key", chinese: chinese)
        }
        if canonicalKey == "warp" {
            return L("Enter Warp API key (wk-...)", chinese: chinese)
        }
        let providerName = displayName(chinese: chinese)
        return String(format: L("Enter %@ API key", chinese: chinese), providerName)
    }
}

/// Registry of built-in provider credentials covering all canonical shared first-party
/// subscription providers.
public enum ProviderCredentialRegistry {
    public static let builtInProviders: [ProviderCredentialDescriptor] = [
        ProviderCredentialDescriptor(
            canonicalKey: "z.ai",
            keychainAccount: KeychainStore.glmAccount,
            environmentVariables: ["GLM_API_KEY", "ZAI_API_KEY"],
            supportsLocalZCodeConfig: true
        ),
        ProviderCredentialDescriptor(
            canonicalKey: "google-one",
            keychainAccount: KeychainStore.providerAccount(for: "google-one"),
            environmentVariables: ["GOOGLE_API_KEY", "GEMINI_API_KEY"]
        ),
        ProviderCredentialDescriptor(
            canonicalKey: "claude",
            keychainAccount: KeychainStore.providerAccount(for: "claude"),
            environmentVariables: ["ANTHROPIC_API_KEY"]
        ),
        ProviderCredentialDescriptor(
            canonicalKey: "codex",
            keychainAccount: KeychainStore.providerAccount(for: "codex"),
            environmentVariables: ["OPENAI_API_KEY"]
        ),
        ProviderCredentialDescriptor(
            canonicalKey: "copilot",
            keychainAccount: KeychainStore.providerAccount(for: "copilot"),
            environmentVariables: ["GITHUB_TOKEN", "COPILOT_API_KEY"],
            supportsLocalGHCLI: true
        ),
        ProviderCredentialDescriptor(
            canonicalKey: "kimi",
            keychainAccount: KeychainStore.providerAccount(for: "kimi"),
            environmentVariables: ["MOONSHOT_API_KEY", "KIMI_API_KEY"]
        ),
        ProviderCredentialDescriptor(
            canonicalKey: "minimax",
            keychainAccount: KeychainStore.providerAccount(for: "minimax"),
            environmentVariables: ["MINIMAX_API_KEY"]
        ),
        ProviderCredentialDescriptor(
            canonicalKey: "opencode-go",
            keychainAccount: KeychainStore.providerAccount(for: "opencode-go"),
            environmentVariables: ["OPENCODE_API_KEY"]
        ),
        ProviderCredentialDescriptor(
            canonicalKey: "cursor",
            keychainAccount: KeychainStore.providerAccount(for: "cursor"),
            environmentVariables: ["CURSOR_API_KEY"],
            supportsLocalCursorState: true
        ),
        ProviderCredentialDescriptor(
            canonicalKey: "kiro",
            keychainAccount: KeychainStore.providerAccount(for: "kiro"),
            environmentVariables: ["KIRO_API_KEY"],
            supportsLocalKiroState: true
        ),
        ProviderCredentialDescriptor(
            canonicalKey: "warp",
            keychainAccount: KeychainStore.providerAccount(for: "warp"),
            environmentVariables: ["WARP_API_KEY"]
        )
    ]

    /// Standard environment variable mappings for non-built-in catalog API providers.
    public static let extraProviderEnvironmentVariables: [String: [String]] = [
        "deepseek": ["DEEPSEEK_API_KEY"],
        "openrouter": ["OPENROUTER_API_KEY"],
        "mistral": ["MISTRAL_API_KEY"],
        "cohere": ["COHERE_API_KEY", "CO_API_KEY"],
        "perplexity": ["PERPLEXITY_API_KEY", "PPLX_API_KEY"],
        "doubao": ["ARK_API_KEY", "DOUBAO_API_KEY"],
        "hunyuan": ["HUNYUAN_API_KEY"],
        "wenxin": ["QIANFAN_API_KEY", "WENXIN_API_KEY"],
        "stepfun": ["STEPFUN_API_KEY"],
        "nvidia": ["NVIDIA_API_KEY"],
        "meta": ["META_API_KEY", "LLAMA_API_KEY"],
        "grok": ["XAI_API_KEY", "GROK_API_KEY"],
        "qwen": ["DASHSCOPE_API_KEY", "QWEN_API_KEY"]
    ]

    public static let allEnvironmentVariables: [String] =
        builtInProviders.flatMap(\.environmentVariables)
            + extraProviderEnvironmentVariables.keys.sorted().flatMap { extraProviderEnvironmentVariables[$0] ?? [] }

    public static func descriptor(for rawProviderKey: String) -> ProviderCredentialDescriptor? {
        let canonical = SubscriptionAttribution.canonicalKey(for: rawProviderKey)
        guard !canonical.isEmpty else { return nil }
        return builtInProviders.first { $0.canonicalKey == canonical }
    }

    public static func resolvedDescriptor(for rawProviderKey: String) -> ProviderCredentialDescriptor {
        if let existing = descriptor(for: rawProviderKey) {
            return existing
        }
        let normalized = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        let key = normalized.isEmpty
            ? rawProviderKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            : normalized
        return ProviderCredentialDescriptor(
            canonicalKey: key,
            keychainAccount: KeychainStore.providerAccount(for: key),
            environmentVariables: extraProviderEnvironmentVariables[key] ?? []
        )
    }

    /// Resolves a provider's credential in strict priority order:
    /// 1. Mapped process environment variables (`descriptor.environmentVariables`)
    /// 2. Provider-specific local configuration (`~/.zcode/cli/config.json` for Z.ai,
    ///    bounded `gh auth token` CLI fallback for Copilot, or `state.vscdb` for Cursor)
    /// 3. macOS Keychain API key (`descriptor.keychainAccount`)
    /// 4. macOS Keychain Browser OAuth token (`KeychainStore.providerOAuthAccount(for:)`)
    /// 5. macOS Keychain Manual Session Key (`descriptor.sessionKeychainAccount`).
    public static func resolveCredential(
        for rawProviderKey: String,
        keychain: APIKeyStoring,
        environment: [String: String],
        localConfigURL: URL,
        cursorStateDBURL: URL? = nil,
        kiroDatabaseURL: URL? = nil,
        ghAuthTokenProvider: (() -> String?)? = nil
    ) -> (key: String?, source: APIKeySource) {
        let descriptor = resolvedDescriptor(for: rawProviderKey)
        for envVar in descriptor.environmentVariables {
            if let raw = environment[envVar] {
                let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty {
                    ZMeterLogger.registerSensitiveValue(value, forKey: descriptor.keychainAccount)
                    return (value, .environment)
                }
            }
        }
        if let localKey = resolveLocalConfigCredential(
            for: descriptor,
            localConfigURL: localConfigURL,
            cursorStateDBURL: cursorStateDBURL,
            kiroDatabaseURL: kiroDatabaseURL,
            ghAuthTokenProvider: ghAuthTokenProvider
        ) {
            ZMeterLogger.registerSensitiveValue(localKey, forKey: descriptor.keychainAccount)
            return (localKey, .localConfig)
        }
        if let keychainKey = keychain.readKey(account: descriptor.keychainAccount), !keychainKey.isEmpty {
            ZMeterLogger.registerSensitiveValue(keychainKey, forKey: descriptor.keychainAccount)
            return (keychainKey, .keychain)
        }
        if ProviderAuthMode.supportsBrowserOAuth(for: descriptor.canonicalKey),
           let oauthPayload = keychain.readOAuthToken(forProvider: descriptor.canonicalKey)
        {
            return (oauthPayload.accessToken, .oauthToken)
        }
        if ProviderAuthMode.supportsSessionKey(for: descriptor.canonicalKey),
           let sessionKey = keychain.readSessionKey(forProvider: descriptor.canonicalKey)
        {
            ZMeterLogger.registerSensitiveValue(sessionKey, forKey: descriptor.sessionKeychainAccount)
            return (sessionKey, .sessionKey)
        }
        ZMeterLogger.registerSensitiveValue(nil, forKey: descriptor.keychainAccount)
        return (nil, .none)
    }

    /// Resolves a provider's active web-session credential (Browser OAuth token preferred over
    /// manual session key, falling back to local editor state for Cursor).
    public static func resolveWebSessionCredential(
        for rawProviderKey: String,
        keychain: APIKeyStoring,
        cursorStateDBURL: URL? = nil
    ) -> WebSessionCredential? {
        let descriptor = resolvedDescriptor(for: rawProviderKey)
        if ProviderAuthMode.supportsBrowserOAuth(for: descriptor.canonicalKey),
           let oauthPayload = keychain.readOAuthToken(forProvider: descriptor.canonicalKey)
        {
            return .oauthToken(oauthPayload)
        }
        if ProviderAuthMode.supportsSessionKey(for: descriptor.canonicalKey),
           let sessionKey = keychain.readSessionKey(forProvider: descriptor.canonicalKey)
        {
            ZMeterLogger.registerSensitiveValue(sessionKey, forKey: descriptor.sessionKeychainAccount)
            return .sessionKey(sessionKey)
        }
        return resolveLocalWebSessionCredential(
            for: descriptor.canonicalKey,
            cursorStateDBURL: cursorStateDBURL
        )
    }

    /// Resolved single-provider credential and its isolated environment variable mapping.
    public struct ResolvedProviderEnvironment: Equatable, Sendable {
        public let environment: [String: String]
        public let key: String?
        public let source: APIKeySource

        public init(environment: [String: String], key: String?, source: APIKeySource) {
            self.environment = environment
            self.key = key
            self.source = source
        }
    }
}

extension ProviderCredentialRegistry {
    /// Resolves a single provider's credential and builds its isolated environment variable mapping.
    public static func resolvedEnvironment(
        for rawProviderKey: String,
        keychain: APIKeyStoring,
        environment: [String: String],
        localConfigURL: URL,
        cursorStateDBURL: URL? = nil,
        kiroDatabaseURL: URL? = nil,
        ghAuthTokenProvider: (() -> String?)? = nil
    ) -> ResolvedProviderEnvironment {
        let descriptor = resolvedDescriptor(for: rawProviderKey)
        let resolved = resolveCredential(
            for: descriptor.canonicalKey,
            keychain: keychain,
            environment: environment,
            localConfigURL: localConfigURL,
            cursorStateDBURL: cursorStateDBURL,
            kiroDatabaseURL: kiroDatabaseURL,
            ghAuthTokenProvider: ghAuthTokenProvider
        )
        guard let key = resolved.key, !key.isEmpty else {
            return ResolvedProviderEnvironment(environment: [:], key: nil, source: resolved.source)
        }
        let isLocalCursorSession = descriptor.supportsLocalCursorState && resolved.source == .localConfig
        guard !resolved.source.isWebSessionBacked, !isLocalCursorSession else {
            return ResolvedProviderEnvironment(environment: [:], key: key, source: resolved.source)
        }
        var injected: [String: String] = [:]
        for envVar in descriptor.environmentVariables {
            injected[envVar] = key
        }
        return ResolvedProviderEnvironment(environment: injected, key: key, source: resolved.source)
    }

    /// Resolves only API-key credentials (Environment > Local Config > Keychain API key), skipping web-session slots.
    public static func resolvedAPIKeyEnvironment(
        for rawProviderKey: String,
        keychain: APIKeyStoring,
        environment: [String: String],
        localConfigURL: URL,
        cursorStateDBURL: URL? = nil,
        kiroDatabaseURL: URL? = nil,
        ghAuthTokenProvider: (() -> String?)? = nil
    ) -> ResolvedProviderEnvironment {
        let descriptor = resolvedDescriptor(for: rawProviderKey)
        for envVar in descriptor.environmentVariables {
            if let raw = environment[envVar] {
                let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty {
                    ZMeterLogger.registerSensitiveValue(value, forKey: descriptor.keychainAccount)
                    return makeInjectedEnvironment(key: value, source: .environment, descriptor: descriptor)
                }
            }
        }
        if let localKey = resolveLocalConfigCredential(
            for: descriptor,
            localConfigURL: localConfigURL,
            cursorStateDBURL: cursorStateDBURL,
            kiroDatabaseURL: kiroDatabaseURL,
            ghAuthTokenProvider: ghAuthTokenProvider
        ) {
            ZMeterLogger.registerSensitiveValue(localKey, forKey: descriptor.keychainAccount)
            if descriptor.supportsLocalCursorState {
                return ResolvedProviderEnvironment(environment: [:], key: localKey, source: .localConfig)
            }
            return makeInjectedEnvironment(key: localKey, source: .localConfig, descriptor: descriptor)
        }
        if let keychainKey = keychain.readKey(account: descriptor.keychainAccount), !keychainKey.isEmpty {
            ZMeterLogger.registerSensitiveValue(keychainKey, forKey: descriptor.keychainAccount)
            return makeInjectedEnvironment(key: keychainKey, source: .keychain, descriptor: descriptor)
        }
        return ResolvedProviderEnvironment(environment: [:], key: nil, source: .none)
    }

    private static func makeInjectedEnvironment(
        key: String,
        source: APIKeySource,
        descriptor: ProviderCredentialDescriptor
    ) -> ResolvedProviderEnvironment {
        var injected: [String: String] = [:]
        for envVar in descriptor.environmentVariables {
            injected[envVar] = key
        }
        return ResolvedProviderEnvironment(environment: injected, key: key, source: source)
    }

    /// Collects all resolved built-in, mapped non-built-in, and valid custom-mapped provider
    /// credentials into the environment variables injected into `tokscale usage --json`.
    public static func resolvedTokscaleEnvironment(
        keychain: APIKeyStoring,
        environment: [String: String],
        localConfigURL: URL,
        excludingProvider: String? = nil,
        customProviderEnvVars: [String: String] = [:]
    ) -> [String: String] {
        keychain.preloadCache()
        var injected: [String: String] = [:]
        let allProviderKeys = builtInProviders.map(\.canonicalKey) + extraProviderEnvironmentVariables.keys.sorted()
        for providerKey in allProviderKeys {
            if let excludingProvider, providerKey == excludingProvider {
                continue
            }
            let resolved = resolvedEnvironment(
                for: providerKey,
                keychain: keychain,
                environment: environment,
                localConfigURL: localConfigURL
            )
            for (envVar, value) in resolved.environment {
                injected[envVar] = value
            }
        }
        injectCustomProviderEnvironment(
            customProviderEnvVars: customProviderEnvVars,
            keychain: keychain,
            environment: environment,
            excludingProvider: excludingProvider,
            into: &injected
        )
        return injected
    }

    private static func resolveLocalConfigCredential(
        for descriptor: ProviderCredentialDescriptor,
        localConfigURL: URL,
        cursorStateDBURL: URL?,
        kiroDatabaseURL: URL?,
        ghAuthTokenProvider: (() -> String?)?
    ) -> String? {
        if descriptor.supportsLocalZCodeConfig, let localKey = readLocalZCodeAPIKey(at: localConfigURL) {
            return localKey
        }
        if descriptor.supportsLocalGHCLI,
           let rawToken = ghAuthTokenProvider?()?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawToken.isEmpty
        {
            return rawToken
        }
        if descriptor.supportsLocalCursorState,
           let dbURL = cursorStateDBURL,
           let localToken = CursorLocalTokenReader.readAccessToken(at: dbURL)
        {
            return localToken
        }
        if descriptor.supportsLocalKiroState,
           let dbURL = kiroDatabaseURL,
           let localToken = KiroLocalTokenReader.readAccessToken(at: dbURL)
        {
            return localToken
        }
        return nil
    }

    private static func readLocalZCodeAPIKey(at localConfigURL: URL) -> String? {
        let maxBytes = BoundedFileReader.maxLocalConfigBytes
        guard let data = BoundedFileReader.readData(at: localConfigURL, maxBytes: maxBytes),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let model = json["model"] as? [String: Any], let main = model["main"] as? [String: Any],
              let rawKey = main["apiKey"] as? String else { return nil }
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
