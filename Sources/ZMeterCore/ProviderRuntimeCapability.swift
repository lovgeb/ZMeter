import Foundation

/// Typed runtime capability classification describing how ZMeter consumes a provider's credentials.
public enum ProviderRuntimeCapability: Equatable, Hashable, Sendable {
    /// Built-in provider supporting web-session / live quota polling (e.g. claude, codex, cursor).
    case webSessionAndLiveQuota(envVars: [String])
    /// Built-in provider supporting live quota polling via tokscale or direct API (e.g. z.ai, copilot).
    case liveQuota(envVars: [String])
    /// Built-in provider reading quotas directly from local IDE state files with no API key required.
    case localIDE
    /// Non-built-in provider with native direct balance API polling (deepseek, openrouter).
    case directBalanceAPI(envVars: [String])
    /// Custom provider with a configured declarative HTTPS JSON endpoint, optionally also wired to tokscale env.
    case customEndpointPolling(envVar: String?)
    /// Non-built-in provider with an HTTP connection probe and built-in tokscale env var mapping.
    case connectionProbeAndTokscaleEnv(envVars: [String])
    /// Non-built-in provider with built-in tokscale env var mapping (no HTTP probe).
    case tokscaleEnvMapped(envVars: [String])
    /// Custom or unmapped catalog provider wired to tokscale via a user-configured runtime env var.
    case customTokscaleEnv(envVar: String)
    /// Unmapped catalog or custom provider with no poller, probe, or runtime env var.
    case referenceOnly

    /// Whether any runtime consumer (poller, probe, or `tokscale` env injector) reads credentials for this provider.
    public var hasRuntimeConsumer: Bool {
        self != .referenceOnly
    }

    /// Whether the user can configure a custom `Runtime Env Var` binding for this provider.
    public var supportsCustomEnvVarConfiguration: Bool {
        switch self {
        case .referenceOnly, .customTokscaleEnv, .customEndpointPolling:
            true
        case .webSessionAndLiveQuota, .liveQuota, .localIDE, .directBalanceAPI,
             .connectionProbeAndTokscaleEnv, .tokscaleEnvMapped:
            false
        }
    }

    /// Primary `tokscale` environment variable name when the provider injects a key via env var.
    public var primaryTokscaleEnvVar: String? {
        switch self {
        case let .customTokscaleEnv(envVar):
            envVar
        case let .customEndpointPolling(envVar):
            envVar
        case let .tokscaleEnvMapped(envVars), let .connectionProbeAndTokscaleEnv(envVars):
            envVars.first
        case .webSessionAndLiveQuota, .liveQuota, .localIDE, .directBalanceAPI, .referenceOnly:
            nil
        }
    }

    /// Whether the badge should render in monospaced font (e.g. `Env: MY_GATEWAY_API_KEY`).
    public var usesMonospacedBadge: Bool {
        switch self {
        case .customTokscaleEnv, .tokscaleEnvMapped:
            true
        case .webSessionAndLiveQuota, .liveQuota, .localIDE, .directBalanceAPI,
             .customEndpointPolling, .connectionProbeAndTokscaleEnv, .referenceOnly:
            false
        }
    }

    /// Whether the badge should display a leading active status dot.
    public func showsActiveDot(for source: APIKeySource) -> Bool {
        switch self {
        case .localIDE:
            true
        case .webSessionAndLiveQuota, .liveQuota:
            source != .none
        case .directBalanceAPI, .customEndpointPolling, .connectionProbeAndTokscaleEnv,
             .tokscaleEnvMapped, .customTokscaleEnv, .referenceOnly:
            false
        }
    }

    /// Whether the badge should use positive/active green styling.
    public func isActiveBadge(for source: APIKeySource) -> Bool {
        switch self {
        case .referenceOnly:
            false
        case .customTokscaleEnv, .localIDE:
            true
        case .webSessionAndLiveQuota, .liveQuota, .directBalanceAPI,
             .customEndpointPolling, .connectionProbeAndTokscaleEnv, .tokscaleEnvMapped:
            source != .none
        }
    }

    /// Concise badge label displayed on provider rows in Providers & Keys.
    public func badgeLabel(source: APIKeySource, chinese: Bool = prefersChinese) -> String {
        switch self {
        case .webSessionAndLiveQuota, .liveQuota:
            let base = L("Live Quota", chinese: chinese)
            return source == .none ? base : "\(base) + \(source.displayLabel(chinese: chinese))"
        case .localIDE:
            return L("Local IDE", chinese: chinese)
        case .directBalanceAPI:
            let base = L("Balance API", chinese: chinese)
            return source == .none ? base : "\(base) + \(source.displayLabel(chinese: chinese))"
        case let .customEndpointPolling(envVar):
            if let envVar, !envVar.isEmpty {
                return "\(L("Endpoint", chinese: chinese)) + \(envVar)"
            }
            let base = L("Custom Endpoint", chinese: chinese)
            return source == .none ? base : "\(base) + \(source.displayLabel(chinese: chinese))"
        case .connectionProbeAndTokscaleEnv:
            let base = L("Probe + Env", chinese: chinese)
            return source == .none ? base : "\(base) + \(source.displayLabel(chinese: chinese))"
        case let .tokscaleEnvMapped(envVars):
            if let primary = envVars.first {
                return "Env: \(primary)"
            }
            return L("Tokscale Env", chinese: chinese)
        case let .customTokscaleEnv(envVar):
            return "Env: \(envVar)"
        case .referenceOnly:
            return L("Reference Only", chinese: chinese)
        }
    }

    /// Detailed tooltip explaining how ZMeter uses credentials for this provider at runtime.
    public func tooltip(source: APIKeySource, chinese: Bool = prefersChinese) -> String {
        let sourceNote = source == .none ? "" : " (\(source.displayLabel(chinese: chinese)))"
        switch self {
        case .webSessionAndLiveQuota:
            return L("Supports live quota polling via web session, OAuth, or API key", chinese: chinese) + sourceNote
        case .liveQuota:
            return L("Supports live quota polling and tokscale environment injection", chinese: chinese) + sourceNote
        case .localIDE:
            return L("Reads quotas automatically from local IDE files without an API key", chinese: chinese)
        case .directBalanceAPI:
            return L("Polls live credit balance directly via provider API", chinese: chinese) + sourceNote
        case let .customEndpointPolling(envVar):
            if let envVar {
                return String(
                    format: L("Polls custom JSON endpoint and injects %@ into tokscale", chinese: chinese),
                    envVar
                ) + sourceNote
            }
            return L("Polls live balance from your custom HTTPS JSON endpoint", chinese: chinese) + sourceNote
        case let .connectionProbeAndTokscaleEnv(envVars):
            let list = envVars.joined(separator: ", ")
            return String(
                format: L("Supports connection probing and injects %@ into tokscale", chinese: chinese),
                list
            ) + sourceNote
        case let .tokscaleEnvMapped(envVars):
            let list = envVars.joined(separator: ", ")
            return String(
                format: L("Injects %@ into tokscale subprocess runs", chinese: chinese),
                list
            ) + sourceNote
        case let .customTokscaleEnv(envVar):
            return String(
                format: L("Injects Keychain secret as %@ into tokscale runs", chinese: chinese),
                envVar
            ) + sourceNote
        case .referenceOnly:
            return L(
                "Not wired to runtime. Configure a Runtime Env Var to inject this key into tokscale.",
                chinese: chinese
            )
        }
    }
}

public extension ProviderCredentialRegistry {
    /// Computes the typed runtime capability classification for any built-in, catalog, or custom provider.
    static func runtimeCapability(
        for rawProviderKey: String,
        customProviders: [CustomProviderEntry] = [],
        customProviderEnvVars: [String: String] = [:]
    ) -> ProviderRuntimeCapability {
        let key = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        guard !key.isEmpty else { return .referenceOnly }

        if let builtIn = descriptor(for: key) {
            return builtInRuntimeCapability(for: builtIn)
        }

        if DirectAPIBalancePoller.supports(providerKey: key) {
            return .directBalanceAPI(envVars: extraProviderEnvironmentVariables[key] ?? [])
        }

        if let mappedEnvVars = extraProviderEnvironmentVariables[key], !mappedEnvVars.isEmpty {
            return ProviderConnectionProbe.endpoint(for: key) != nil
                ? .connectionProbeAndTokscaleEnv(envVars: mappedEnvVars)
                : .tokscaleEnvMapped(envVars: mappedEnvVars)
        }

        if let customEntry = customProviders.first(where: { $0.key == key }) {
            return customEntryRuntimeCapability(for: customEntry)
        }

        if let rawEnvVar = customProviderEnvVars[key],
           let envVar = ProviderEnvironmentVariableValidator.sanitize(rawEnvVar)
        {
            return .customTokscaleEnv(envVar: envVar)
        }

        return .referenceOnly
    }

    private static func builtInRuntimeCapability(
        for builtIn: ProviderCredentialDescriptor
    ) -> ProviderRuntimeCapability {
        if builtIn.supportsLocalIDEQuota {
            return .localIDE
        }
        if WebSessionQuotaPoller.supportedProviderKeys.contains(builtIn.canonicalKey) {
            return .webSessionAndLiveQuota(envVars: builtIn.environmentVariables)
        }
        return .liveQuota(envVars: builtIn.environmentVariables)
    }

    private static func customEntryRuntimeCapability(
        for customEntry: CustomProviderEntry
    ) -> ProviderRuntimeCapability {
        let envVar = ProviderEnvironmentVariableValidator.sanitize(customEntry.environmentVariable)
        if customEntry.hasConfiguredEndpoint {
            return .customEndpointPolling(envVar: envVar)
        }
        if let envVar {
            return .customTokscaleEnv(envVar: envVar)
        }
        return .referenceOnly
    }
}

extension ProviderCredentialRegistry {
    static func injectCustomProviderEnvironment(
        customProviderEnvVars: [String: String],
        keychain: APIKeyStoring,
        environment: [String: String],
        excludingProvider: String?,
        into injected: inout [String: String]
    ) {
        guard !customProviderEnvVars.isEmpty else { return }
        let reservedBuiltInEnvVars = Set(allEnvironmentVariables)
        let normalizedExcluded = excludingProvider.map(ProviderCatalog.normalizeProviderKey)

        for rawProviderKey in customProviderEnvVars.keys.sorted() {
            let providerKey = ProviderCatalog.normalizeProviderKey(rawProviderKey)
            guard !providerKey.isEmpty,
                  providerKey != normalizedExcluded,
                  descriptor(for: providerKey) == nil,
                  extraProviderEnvironmentVariables[providerKey] == nil,
                  let envVar = ProviderEnvironmentVariableValidator.sanitize(customProviderEnvVars[rawProviderKey]),
                  !reservedBuiltInEnvVars.contains(envVar),
                  injected[envVar] == nil else { continue }

            let account = KeychainStore.providerAccount(for: providerKey)
            if let rawEnvValue = environment[envVar] {
                let value = rawEnvValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty {
                    ZMeterLogger.registerSensitiveValue(value, forKey: account)
                    injected[envVar] = value
                    continue
                }
            }
            if let rawKeychain = keychain.readKey(account: account) {
                let value = rawKeychain.trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty {
                    ZMeterLogger.registerSensitiveValue(value, forKey: account)
                    injected[envVar] = value
                }
            }
        }
    }
}
