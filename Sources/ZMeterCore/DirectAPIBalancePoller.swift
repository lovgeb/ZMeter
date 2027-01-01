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
        ghAuthTokenProvider: (() -> String?)? = nil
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
            ghAuthTokenProvider: ghAuthTokenProvider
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

    static func resolvePollTargets(
        keychain: APIKeyStoring,
        environment: [String: String],
        localConfigURL: URL,
        pausedProviderKeys: Set<String>,
        customProviders: [CustomProviderEntry] = [],
        ghAuthTokenProvider: (() -> String?)? = nil
    ) -> [PollTarget] {
        let backgroundKeychain = keychain.nonInteractive
        let normalizedPaused = Set(pausedProviderKeys.map(ProviderCatalog.normalizeProviderKey))
        var targets: [PollTarget] = []
        var seenProviders = Set<String>()

        for providerKey in supportedProviderKeys {
            guard !normalizedPaused.contains(providerKey) else { continue }
            let resolved = ProviderCredentialRegistry.resolveCredential(
                for: providerKey,
                keychain: backgroundKeychain,
                environment: environment,
                localConfigURL: localConfigURL,
                ghAuthTokenProvider: ghAuthTokenProvider
            )
            if let key = resolved.key, !key.isEmpty {
                seenProviders.insert(providerKey)
                targets.append(PollTarget(provider: providerKey, apiKey: key, customEntry: nil))
            }
        }

        for rawEntry in customProviders {
            guard let entry = rawEntry.sanitized,
                  entry.hasConfiguredEndpoint,
                  !normalizedPaused.contains(entry.key),
                  !seenProviders.contains(entry.key) else { continue }
            let resolved = ProviderCredentialRegistry.resolveCredential(
                for: entry.key,
                keychain: backgroundKeychain,
                environment: environment,
                localConfigURL: localConfigURL
            )
            if let key = resolved.key, !key.isEmpty {
                seenProviders.insert(entry.key)
                targets.append(PollTarget(provider: entry.key, apiKey: key, customEntry: entry))
            }
        }
        return targets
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

extension DirectAPIBalancePoller {
    static func enqueuePollAll(
        keychain: APIKeyStoring,
        environment: [String: String],
        localConfigURL: URL,
        pausedProviderKeys: Set<String> = [],
        customProviders: [CustomProviderEntry] = [],
        maxConcurrency: Int = defaultMaxConcurrency,
        queue: DispatchQueue = DispatchQueue.global(qos: .utility),
        group: DispatchGroup,
        runner: DirectAPIHTTPTransport.ResponseRunner? = nil,
        ghAuthTokenProvider: (() -> String?)? = nil,
        completion: @escaping ([(provider: String, result: Result<[ProviderQuota], Error>)]) -> Void
    ) {
        let targets = resolvePollTargets(
            keychain: keychain,
            environment: environment,
            localConfigURL: localConfigURL,
            pausedProviderKeys: pausedProviderKeys,
            customProviders: customProviders,
            ghAuthTokenProvider: ghAuthTokenProvider
        )
        guard !targets.isEmpty else {
            completion([])
            return
        }

        let workerCount = min(max(1, maxConcurrency), targets.count)
        let collector = PollResultCollector(count: targets.count, workerCount: workerCount)

        for _ in 0 ..< workerCount {
            group.enter()
            queue.async {
                defer { group.leave() }
                while let index = collector.nextTargetIndex() {
                    let target = targets[index]
                    let outcome: Result<[ProviderQuota], Error>
                    do {
                        let quota: ProviderQuota = if let customEntry = target.customEntry {
                            try fetchCustomBalance(for: customEntry, apiKey: target.apiKey, runner: runner)
                        } else {
                            try fetchBalance(for: target.provider, apiKey: target.apiKey, runner: runner)
                        }
                        outcome = .success([quota])
                    } catch {
                        outcome = .failure(DirectAPIHTTPTransport.mapTransportError(error))
                    }
                    collector.set(index: index, value: (provider: target.provider, result: outcome))
                }
                if let snapshot = collector.completeWorker() {
                    completion(snapshot)
                }
            }
        }
    }
}
