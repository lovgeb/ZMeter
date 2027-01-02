import CryptoKit
import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// Categorized error summary for direct API balance failures used by `SourceHealth`.
public struct DirectAPICategorizedError: Equatable, Sendable {
    public let category: QuotaErrorCategory
    public let exitCode: Int32?
    public let message: String

    public init(category: QuotaErrorCategory, exitCode: Int32?, message: String) {
        self.category = category
        self.exitCode = exitCode
        self.message = message
    }
}

/// Native direct HTTP API balance poller with typed provider adapters for pay-as-you-go API keys.
public enum DirectAPIBalancePoller {
    public static let defaultMaxConcurrency = 3
    public static let supportedProviderKeys: [String] = ["deepseek", "openrouter", "copilot"]

    static let deepSeekBalanceURLString = "https://api.deepseek.com/user/balance"
    static let openRouterCreditsURLString = "https://openrouter.ai/api/v1/credits"
    static let openRouterAuthKeyURLString = "https://openrouter.ai/api/v1/auth/key"
    static let copilotUserURLString = "https://api.github.com/copilot_internal/user"

    enum OpenRouterBalanceRoute: Equatable, Sendable {
        case credits
        case authKey
    }

    private static let openRouterRouteCacheLock = NSLock()
    private static var openRouterRouteCache: [String: OpenRouterBalanceRoute] = [:]

    public static func supports(providerKey rawProviderKey: String) -> Bool {
        let key = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        return supportedProviderKeys.contains(key)
    }

    public static func makeAuthorizedRequest(
        url: URL,
        apiKey: String,
        timeout: TimeInterval = DirectAPIHTTPTransport.defaultTimeout,
        additionalHeaders: [String: String] = [:],
        httpShouldHandleCookies: Bool? = nil
    ) -> URLRequest {
        var request = QuotaPollingSupport.makeJSONGetRequest(
            url: url,
            timeout: timeout,
            headers: ["Authorization": "Bearer \(apiKey)"]
        )
        if let httpShouldHandleCookies {
            request.httpShouldHandleCookies = httpShouldHandleCookies
        }
        for (name, value) in additionalHeaders {
            request.setValue(value, forHTTPHeaderField: name)
        }
        return request
    }

    /// Fetches and parses live credit balance for a single supported provider.
    public static func fetchBalance(
        for rawProviderKey: String,
        apiKey: String,
        timeout: TimeInterval = DirectAPIHTTPTransport.defaultTimeout,
        runner: DirectAPIHTTPTransport.ResponseRunner? = nil
    ) throws -> ProviderQuota {
        let providerKey = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw DirectAPIBalanceError.authenticationFailed(statusCode: 401)
        }
        let descriptor = ProviderCredentialRegistry.resolvedDescriptor(for: providerKey)
        ZMeterLogger.registerSensitiveValue(trimmedKey, forKey: descriptor.keychainAccount)

        let execute: DirectAPIHTTPTransport.ResponseRunner = runner ?? { request in
            try DirectAPIHTTPTransport.performRequest(request)
        }

        switch providerKey {
        case "deepseek":
            return try fetchDeepSeekBalance(apiKey: trimmedKey, timeout: timeout, runner: execute)
        case "openrouter":
            return try fetchOpenRouterBalance(apiKey: trimmedKey, timeout: timeout, runner: execute)
        case "copilot":
            return try fetchCopilotQuota(apiKey: trimmedKey, timeout: timeout, runner: execute)
        default:
            throw DirectAPIBalanceError.invalidURL
        }
    }

    /// Resolves credentials for all supported direct API providers (mapped environment variables
    /// first, then local fallbacks and non-interactive Keychain fallback) plus configured custom
    /// providers with Keychain credentials, skips paused or unconfigured providers, and polls
    /// them concurrently with a bounded concurrency cap.
    public static func pollAll(
        keychain: APIKeyStoring,
        environment: [String: String],
        localConfigURL: URL,
        pausedProviderKeys: Set<String> = [],
        customProviders: [CustomProviderEntry] = [],
        maxConcurrency: Int = defaultMaxConcurrency,
        queue: DispatchQueue = DispatchQueue.global(qos: .utility),
        runner: DirectAPIHTTPTransport.ResponseRunner? = nil,
        ghAuthTokenProvider: (() -> String?)? = nil,
        backoffStore: QuotaBackoffStore? = nil,
        ignoreBackoff: Bool = false,
        now: Date = Date()
    ) -> [(provider: String, result: Result<[ProviderQuota], Error>)] {
        let group = DispatchGroup()
        let resultLock = NSLock()
        var results: [(provider: String, result: Result<[ProviderQuota], Error>)] = []
        enqueuePollAll(
            keychain: keychain,
            environment: environment,
            localConfigURL: localConfigURL,
            pausedProviderKeys: pausedProviderKeys,
            customProviders: customProviders,
            maxConcurrency: maxConcurrency,
            queue: queue,
            group: group,
            runner: runner,
            ghAuthTokenProvider: ghAuthTokenProvider,
            backoffStore: backoffStore,
            ignoreBackoff: ignoreBackoff,
            now: now
        ) { snapshot in
            resultLock.lock()
            results = snapshot
            resultLock.unlock()
        }
        group.wait()
        return results
    }
}

public extension DirectAPIBalancePoller {
    static func categorizeError(_ error: Error) -> DirectAPICategorizedError? {
        if let directError = error as? DirectAPIBalanceError {
            return categorizeDirectError(directError)
        }
        if let probeError = error as? ProviderConnectionTestError {
            return categorizeProbeError(probeError)
        }
        if let transportError = error as? ProviderStatusTransportError {
            return categorizeDirectError(DirectAPIHTTPTransport.mapTransportError(transportError))
        }
        return nil
    }

    static func formatCurrency(_ amount: Double, currency rawCurrency: String) -> String {
        let safeAmount = amount.isFinite ? amount : 0
        let sign = safeAmount < 0 ? "-" : ""
        let magnitude = abs(safeAmount)
        let formatted = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), magnitude)
        let code = rawCurrency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        switch code {
        case "USD":
            return "\(sign)$\(formatted)"
        case "CNY", "RMB":
            return "\(sign)¥\(formatted)"
        case "EUR":
            return "\(sign)€\(formatted)"
        case "GBP":
            return "\(sign)£\(formatted)"
        default:
            return code.isEmpty ? "\(sign)$\(formatted)" : "\(sign)\(code) \(formatted)"
        }
    }
}

extension DirectAPIBalancePoller {
    // MARK: - Helpers

    static func executeHTTP(
        url: URL,
        apiKey: String,
        timeout: TimeInterval,
        additionalHeaders: [String: String] = [:],
        httpShouldHandleCookies: Bool? = nil,
        runner: DirectAPIHTTPTransport.ResponseRunner
    ) throws -> DirectAPIHTTPResponse {
        let request = makeAuthorizedRequest(
            url: url,
            apiKey: apiKey,
            timeout: timeout,
            additionalHeaders: additionalHeaders,
            httpShouldHandleCookies: httpShouldHandleCookies
        )
        return try QuotaPollingSupport.executeMappedRequest(request, runner: runner)
    }

    struct PollTarget: Sendable {
        let provider: String
        let apiKey: String
        let customEntry: CustomProviderEntry?
    }

    struct TargetResolutionOptions {
        let pausedProviderKeys: Set<String>
        let customProviders: [CustomProviderEntry]
        let ghAuthTokenProvider: (() -> String?)?
        let backoff: QuotaBackoffContext
    }

    static func resolvePollTargets(
        keychain: APIKeyStoring,
        environment: [String: String],
        localConfigURL: URL,
        pausedProviderKeys: Set<String>,
        customProviders: [CustomProviderEntry] = [],
        ghAuthTokenProvider: (() -> String?)? = nil
    ) -> [PollTarget] {
        let options = TargetResolutionOptions(
            pausedProviderKeys: pausedProviderKeys,
            customProviders: customProviders,
            ghAuthTokenProvider: ghAuthTokenProvider,
            backoff: QuotaBackoffContext()
        )
        return resolvePollEntries(
            keychain: keychain,
            environment: environment,
            localConfigURL: localConfigURL,
            options: options
        ).compactMap { entry in
            if case let .poll(target) = entry { return target }
            return nil
        }
    }

    static func resolvePollEntries(
        keychain: APIKeyStoring,
        environment: [String: String],
        localConfigURL: URL,
        options: TargetResolutionOptions
    ) -> [QuotaPollingSupport.ResolvedPollTarget<PollTarget>] {
        let backgroundKeychain = keychain.nonInteractive
        let normalizedPaused = Set(options.pausedProviderKeys.map(ProviderCatalog.normalizeProviderKey))
        var entries: [QuotaPollingSupport.ResolvedPollTarget<PollTarget>] = []
        var seenProviders = Set<String>()

        for providerKey in supportedProviderKeys {
            guard !normalizedPaused.contains(providerKey) else { continue }
            if !options.backoff.ignore,
               let remaining = options.backoff.store?.remainingBackoff(
                   for: .directAPI(provider: providerKey),
                   at: options.backoff.now
               )
            {
                seenProviders.insert(providerKey)
                entries.append(.rateLimited(provider: providerKey, retryAfter: remaining))
                continue
            }
            let resolved = ProviderCredentialRegistry.resolveCredential(
                for: providerKey,
                keychain: backgroundKeychain,
                environment: environment,
                localConfigURL: localConfigURL,
                ghAuthTokenProvider: options.ghAuthTokenProvider
            )
            if let key = resolved.key, !key.isEmpty {
                seenProviders.insert(providerKey)
                entries.append(.poll(PollTarget(provider: providerKey, apiKey: key, customEntry: nil)))
            }
        }

        entries.append(contentsOf: resolveCustomPollEntries(
            customProviders: options.customProviders,
            backgroundKeychain: backgroundKeychain,
            normalizedPaused: normalizedPaused,
            seenProviders: &seenProviders,
            backoff: options.backoff
        ))
        return entries
    }

    private static func resolveCustomPollEntries(
        customProviders: [CustomProviderEntry],
        backgroundKeychain: APIKeyStoring,
        normalizedPaused: Set<String>,
        seenProviders: inout Set<String>,
        backoff: QuotaBackoffContext
    ) -> [QuotaPollingSupport.ResolvedPollTarget<PollTarget>] {
        var entries: [QuotaPollingSupport.ResolvedPollTarget<PollTarget>] = []
        for rawEntry in customProviders {
            guard let entry = rawEntry.sanitized,
                  !ProviderCatalog.isReservedProviderKey(entry.key),
                  entry.hasConfiguredEndpoint,
                  !normalizedPaused.contains(entry.key),
                  !seenProviders.contains(entry.key) else { continue }
            if !backoff.ignore,
               let remaining = backoff.store?.remainingBackoff(
                   for: .directAPI(provider: entry.key),
                   at: backoff.now
               )
            {
                seenProviders.insert(entry.key)
                entries.append(.rateLimited(provider: entry.key, retryAfter: remaining))
                continue
            }
            let account = KeychainStore.providerAccount(for: entry.key)
            if let rawKey = backgroundKeychain.readKey(account: account) {
                let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
                if !key.isEmpty {
                    ZMeterLogger.registerSensitiveValue(key, forKey: account)
                    seenProviders.insert(entry.key)
                    entries.append(.poll(PollTarget(provider: entry.key, apiKey: key, customEntry: entry)))
                }
            }
        }
        return entries
    }

    static func validateSuccessStatus(_ statusCode: Int, retryAfter: TimeInterval? = nil) throws {
        switch statusCode {
        case 200 ... 299:
            return
        case 401, 403:
            throw DirectAPIBalanceError.authenticationFailed(statusCode: statusCode)
        case 429:
            throw DirectAPIBalanceError.rateLimited(retryAfter: retryAfter)
        default:
            throw DirectAPIBalanceError.httpStatus(statusCode)
        }
    }

    static func cachedOpenRouterRoute(for apiKey: String) -> OpenRouterBalanceRoute? {
        let cacheKey = openRouterRouteCacheKey(for: apiKey)
        openRouterRouteCacheLock.lock()
        defer { openRouterRouteCacheLock.unlock() }
        return openRouterRouteCache[cacheKey]
    }

    static func storeCachedOpenRouterRoute(_ route: OpenRouterBalanceRoute, for apiKey: String) {
        let cacheKey = openRouterRouteCacheKey(for: apiKey)
        openRouterRouteCacheLock.lock()
        openRouterRouteCache[cacheKey] = route
        openRouterRouteCacheLock.unlock()
    }

    static func invalidateCachedOpenRouterRoute(for apiKey: String) {
        let cacheKey = openRouterRouteCacheKey(for: apiKey)
        openRouterRouteCacheLock.lock()
        openRouterRouteCache.removeValue(forKey: cacheKey)
        openRouterRouteCacheLock.unlock()
    }

    static func clearOpenRouterRouteCache() {
        openRouterRouteCacheLock.lock()
        openRouterRouteCache.removeAll()
        openRouterRouteCacheLock.unlock()
    }

    private static func openRouterRouteCacheKey(for apiKey: String) -> String {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        return SHA256.hash(data: Data(trimmed.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

private extension DirectAPIBalancePoller {
    static func categorizeDirectError(_ error: DirectAPIBalanceError) -> DirectAPICategorizedError {
        switch error {
        case let .authenticationFailed(code):
            DirectAPICategorizedError(
                category: .authExpired,
                exitCode: Int32(code),
                message: error.redactedDescription
            )
        case .rateLimited:
            DirectAPICategorizedError(
                category: .rateLimited,
                exitCode: 429,
                message: error.redactedDescription
            )
        case .timedOut:
            DirectAPICategorizedError(
                category: .timeout,
                exitCode: nil,
                message: error.redactedDescription
            )
        case let .httpStatus(code):
            DirectAPICategorizedError(
                category: .executionFailed,
                exitCode: Int32(code),
                message: error.redactedDescription
            )
        case .malformedResponse, .responseTooLarge:
            DirectAPICategorizedError(
                category: .invalidOutput,
                exitCode: nil,
                message: error.redactedDescription
            )
        case .disallowedRedirect, .invalidURL:
            DirectAPICategorizedError(
                category: .executionFailed,
                exitCode: nil,
                message: error.redactedDescription
            )
        case .networkError:
            DirectAPICategorizedError(
                category: .unknown,
                exitCode: nil,
                message: error.redactedDescription
            )
        }
    }

    static func categorizeProbeError(_ error: ProviderConnectionTestError) -> DirectAPICategorizedError {
        switch error {
        case .missingCredential:
            DirectAPICategorizedError(category: .authExpired, exitCode: nil, message: "Missing API key")
        case let .authenticationFailed(code):
            DirectAPICategorizedError(
                category: .authExpired,
                exitCode: Int32(code),
                message: "HTTP \(code) authentication failed"
            )
        case let .httpStatus(code):
            DirectAPICategorizedError(
                category: .executionFailed,
                exitCode: Int32(code),
                message: "HTTP \(code)"
            )
        case .timedOut:
            DirectAPICategorizedError(category: .timeout, exitCode: nil, message: "Request timed out")
        case let .networkError(message):
            DirectAPICategorizedError(
                category: .unknown,
                exitCode: nil,
                message: ZMeterLogger.redact(message)
            )
        }
    }
}
