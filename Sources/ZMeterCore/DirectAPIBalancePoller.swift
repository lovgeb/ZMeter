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
    public static let supportedProviderKeys: [String] = ["deepseek", "openrouter", "copilot", "warp", "kiro"]

    static let deepSeekBalanceURLString = "https://api.deepseek.com/user/balance"
    static let openRouterCreditsURLString = "https://openrouter.ai/api/v1/credits"
    static let openRouterAuthKeyURLString = "https://openrouter.ai/api/v1/auth/key"
    static let copilotUserURLString = "https://api.github.com/copilot_internal/user"
    static let warpGraphQLURLString = "https://app.warp.dev/graphql/v2?op=GetRequestLimitInfo"
    static let kiroUsageLimitsURLString = "https://codewhisperer.us-east-1.amazonaws.com/"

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
        case "warp":
            return try fetchWarpQuota(apiKey: trimmedKey, timeout: timeout, runner: execute)
        case "kiro":
            return try fetchKiroQuota(apiKey: trimmedKey, timeout: timeout, runner: execute)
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
        kiroDatabaseURL: URL? = nil,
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
            kiroDatabaseURL: kiroDatabaseURL,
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

    static func formatCreditCount(_ amount: Double) -> String {
        let safeAmount = amount.isFinite ? max(0, amount) : 0
        let roundedWhole = safeAmount.rounded()
        let isWhole = abs(safeAmount - roundedWhole) < 0.005
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = isWhole ? 0 : 1
        let value = isWhole ? roundedWhole : safeAmount
        return formatter.string(from: NSNumber(value: value))
            ?? String(format: isWhole ? "%.0f" : "%.1f", locale: Locale(identifier: "en_US_POSIX"), value)
    }
}

extension DirectAPIBalancePoller {
    // MARK: - Helpers

    struct DirectAPIPostConfig {
        let url: URL
        let apiKey: String
        let body: Data
        let contentType: String
        let timeout: TimeInterval
        let additionalHeaders: [String: String]
        let httpShouldHandleCookies: Bool

        init(
            url: URL,
            apiKey: String,
            body: Data,
            contentType: String = "application/json",
            timeout: TimeInterval = DirectAPIHTTPTransport.defaultTimeout,
            additionalHeaders: [String: String] = [:],
            httpShouldHandleCookies: Bool = false
        ) {
            self.url = url
            self.apiKey = apiKey
            self.body = body
            self.contentType = contentType
            self.timeout = timeout
            self.additionalHeaders = additionalHeaders
            self.httpShouldHandleCookies = httpShouldHandleCookies
        }
    }

    static func makeAuthorizedPostRequest(_ config: DirectAPIPostConfig) -> URLRequest {
        var request = URLRequest(
            url: config.url,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: config.timeout
        )
        request.httpMethod = "POST"
        request.httpBody = config.body
        request.httpShouldHandleCookies = config.httpShouldHandleCookies
        request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(config.contentType, forHTTPHeaderField: "Content-Type")
        for (name, value) in config.additionalHeaders {
            request.setValue(value, forHTTPHeaderField: name)
        }
        return request
    }

    static func executePostHTTP(
        _ config: DirectAPIPostConfig,
        runner: DirectAPIHTTPTransport.ResponseRunner
    ) throws -> DirectAPIHTTPResponse {
        let request = makeAuthorizedPostRequest(config)
        return try QuotaPollingSupport.executeMappedRequest(request, runner: runner)
    }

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
