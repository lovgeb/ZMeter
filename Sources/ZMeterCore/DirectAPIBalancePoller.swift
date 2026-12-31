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

    public static func supports(providerKey rawProviderKey: String) -> Bool {
        let key = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        return supportedProviderKeys.contains(key)
    }

    public static func primaryEndpointURL(for rawProviderKey: String) -> URL? {
        switch ProviderCatalog.normalizeProviderKey(rawProviderKey) {
        case "deepseek":
            URL(string: deepSeekBalanceURLString)
        case "openrouter":
            URL(string: openRouterCreditsURLString)
        case "copilot":
            URL(string: copilotUserURLString)
        default:
            nil
        }
    }

    public static func makeAuthorizedRequest(
        url: URL,
        apiKey: String,
        timeout: TimeInterval = DirectAPIHTTPTransport.defaultTimeout,
        additionalHeaders: [String: String] = [:],
        httpShouldHandleCookies: Bool? = nil
    ) -> URLRequest {
        var request = URLRequest(
            url: url,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: timeout
        )
        request.httpMethod = "GET"
        if let httpShouldHandleCookies {
            request.httpShouldHandleCookies = httpShouldHandleCookies
        }
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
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

    /// Resolves credentials for all supported direct API providers (Keychain first, then mapped
    /// environment variables and local fallbacks), skips paused or unconfigured providers, and polls
    /// them concurrently with a bounded concurrency cap.
    public static func pollAll(
        keychain: APIKeyStoring,
        environment: [String: String],
        localConfigURL: URL,
        pausedProviderKeys: Set<String> = [],
        maxConcurrency: Int = defaultMaxConcurrency,
        queue: DispatchQueue = DispatchQueue.global(qos: .utility),
        runner: DirectAPIHTTPTransport.ResponseRunner? = nil,
        ghAuthTokenProvider: (() -> String?)? = nil
    ) -> [(provider: String, result: Result<[ProviderQuota], Error>)] {
        let normalizedPaused = Set(pausedProviderKeys.map(ProviderCatalog.normalizeProviderKey))
        var targets: [(provider: String, apiKey: String)] = []

        for providerKey in supportedProviderKeys {
            guard !normalizedPaused.contains(providerKey) else { continue }
            let resolved = ProviderCredentialRegistry.resolveCredential(
                for: providerKey,
                keychain: keychain,
                environment: environment,
                localConfigURL: localConfigURL,
                ghAuthTokenProvider: ghAuthTokenProvider
            )
            if let key = resolved.key, !key.isEmpty {
                targets.append((provider: providerKey, apiKey: key))
            }
        }
        guard !targets.isEmpty else { return [] }

        let semaphore = DispatchSemaphore(value: max(1, maxConcurrency))
        let group = DispatchGroup()
        let collector = PollResultCollector(count: targets.count)

        for (index, target) in targets.enumerated() {
            group.enter()
            queue.async {
                semaphore.wait()
                defer {
                    semaphore.signal()
                    group.leave()
                }
                let outcome: Result<[ProviderQuota], Error>
                do {
                    let quota = try fetchBalance(for: target.provider, apiKey: target.apiKey, runner: runner)
                    outcome = .success([quota])
                } catch {
                    outcome = .failure(DirectAPIHTTPTransport.mapTransportError(error))
                }
                collector.set(index: index, value: (provider: target.provider, result: outcome))
            }
        }

        group.wait()
        return collector.snapshot()
    }

    private final class PollResultCollector: @unchecked Sendable {
        private let lock = NSLock()
        private var slots: [(provider: String, result: Result<[ProviderQuota], Error>)?]

        init(count: Int) {
            slots = Array(repeating: nil, count: count)
        }

        func set(index: Int, value: (provider: String, result: Result<[ProviderQuota], Error>)) {
            lock.lock()
            slots[index] = value
            lock.unlock()
        }

        func snapshot() -> [(provider: String, result: Result<[ProviderQuota], Error>)] {
            lock.lock()
            let values = slots.compactMap { $0 }
            lock.unlock()
            return values
        }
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
        do {
            return try runner(request)
        } catch {
            throw DirectAPIHTTPTransport.mapTransportError(error)
        }
    }

    static func validateSuccessStatus(_ statusCode: Int) throws {
        switch statusCode {
        case 200 ... 299:
            return
        case 401, 403:
            throw DirectAPIBalanceError.authenticationFailed(statusCode: statusCode)
        default:
            throw DirectAPIBalanceError.httpStatus(statusCode)
        }
    }

    private static func categorizeDirectError(_ error: DirectAPIBalanceError) -> DirectAPICategorizedError {
        switch error {
        case let .authenticationFailed(code):
            DirectAPICategorizedError(
                category: .authExpired,
                exitCode: Int32(code),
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

    private static func categorizeProbeError(_ error: ProviderConnectionTestError) -> DirectAPICategorizedError {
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
