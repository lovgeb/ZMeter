import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

public extension DirectAPIBalancePoller {
    /// Fetches and parses live credit balance for a single supported provider asynchronously.
    static func fetchBalanceAsync(
        for rawProviderKey: String,
        apiKey: String,
        timeout: TimeInterval = DirectAPIHTTPTransport.defaultTimeout,
        runner: DirectAPIHTTPTransport.AsyncResponseRunner? = nil
    ) async throws -> ProviderQuota {
        let providerKey = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw DirectAPIBalanceError.authenticationFailed(statusCode: 401)
        }
        let descriptor = ProviderCredentialRegistry.resolvedDescriptor(for: providerKey)
        ZMeterLogger.registerSensitiveValue(trimmedKey, forKey: descriptor.keychainAccount)

        let execute: DirectAPIHTTPTransport.AsyncResponseRunner = runner ?? { request in
            try await DirectAPIHTTPTransport.performRequestAsync(request)
        }

        switch providerKey {
        case "amp":
            return try await fetchAmpQuotaAsync(apiKey: trimmedKey, timeout: timeout, runner: execute)
        case "copilot":
            return try await fetchCopilotQuotaAsync(apiKey: trimmedKey, timeout: timeout, runner: execute)
        case "deepseek":
            return try await fetchDeepSeekBalanceAsync(apiKey: trimmedKey, timeout: timeout, runner: execute)
        case "droid":
            return try await fetchFactoryDroidQuotaAsync(apiKey: trimmedKey, timeout: timeout, runner: execute)
        case "kiro":
            return try await fetchKiroQuotaAsync(apiKey: trimmedKey, timeout: timeout, runner: execute)
        case "openrouter":
            return try await fetchOpenRouterBalanceAsync(apiKey: trimmedKey, timeout: timeout, runner: execute)
        case "warp":
            return try await fetchWarpQuotaAsync(apiKey: trimmedKey, timeout: timeout, runner: execute)
        case "zed":
            return try await fetchZedQuotaAsync(apiKey: trimmedKey, timeout: timeout, runner: execute)
        default:
            throw DirectAPIBalanceError.invalidURL
        }
    }

    /// Resolves credentials for all supported direct API providers and configured custom providers,
    /// then polls them concurrently using bounded Swift structured concurrency without blocking GCD worker threads.
    static func pollAllAsync(
        keychain: APIKeyStoring,
        environment: [String: String],
        localConfigURL: URL,
        ampSecretsURL: URL? = nil,
        pausedProviderKeys: Set<String> = [],
        customProviders: [CustomProviderEntry] = [],
        maxConcurrency: Int = defaultMaxConcurrency,
        runner: DirectAPIHTTPTransport.AsyncResponseRunner? = nil,
        kiroDatabaseURL: URL? = nil,
        ghAuthTokenProvider: (() -> String?)? = nil,
        backoffStore: QuotaBackoffStore? = nil,
        ignoreBackoff: Bool = false,
        now: Date = Date()
    ) async -> [(provider: String, result: Result<[ProviderQuota], Error>)] {
        let backoff = QuotaBackoffContext(store: backoffStore, ignore: ignoreBackoff, now: now)
        let options = TargetResolutionOptions(
            pausedProviderKeys: pausedProviderKeys,
            customProviders: customProviders,
            kiroDatabaseURL: kiroDatabaseURL,
            ghAuthTokenProvider: ghAuthTokenProvider,
            ampSecretsURL: ampSecretsURL,
            backoff: backoff
        )
        let entries = await QuotaPollingSupport.runOnDispatchQueue {
            resolvePollEntries(
                keychain: keychain,
                environment: environment,
                localConfigURL: localConfigURL,
                options: options
            )
        }
        return await QuotaPollingSupport.pollResolvedTargetsAsync(
            entries: entries,
            maxConcurrency: maxConcurrency,
            backoff: backoff,
            source: { .directAPI(provider: $0.provider) },
            fetch: { target in
                if let customEntry = target.customEntry {
                    return try await fetchCustomBalanceAsync(for: customEntry, apiKey: target.apiKey, runner: runner)
                }
                return try await fetchBalanceAsync(for: target.provider, apiKey: target.apiKey, runner: runner)
            }
        )
    }
}

extension DirectAPIBalancePoller {
    static func enqueuePollAll(
        keychain: APIKeyStoring,
        environment: [String: String],
        localConfigURL: URL,
        ampSecretsURL: URL? = nil,
        pausedProviderKeys: Set<String> = [],
        customProviders: [CustomProviderEntry] = [],
        maxConcurrency: Int = defaultMaxConcurrency,
        queue: DispatchQueue = DispatchQueue.global(qos: .utility),
        group: DispatchGroup,
        runner: DirectAPIHTTPTransport.ResponseRunner? = nil,
        kiroDatabaseURL: URL? = nil,
        ghAuthTokenProvider: (() -> String?)? = nil,
        backoffStore: QuotaBackoffStore? = nil,
        ignoreBackoff: Bool = false,
        now: Date = Date(),
        completion: @escaping ([(provider: String, result: Result<[ProviderQuota], Error>)]) -> Void
    ) {
        let targets = resolvePollTargets(
            keychain: keychain,
            environment: environment,
            localConfigURL: localConfigURL,
            ampSecretsURL: ampSecretsURL,
            pausedProviderKeys: pausedProviderKeys,
            customProviders: customProviders,
            kiroDatabaseURL: kiroDatabaseURL,
            ghAuthTokenProvider: ghAuthTokenProvider
        )
        let dispatch = QuotaWorkerDispatch(
            maxConcurrency: maxConcurrency,
            queue: queue,
            group: group,
            backoff: QuotaBackoffContext(store: backoffStore, ignore: ignoreBackoff, now: now)
        )
        QuotaPollingSupport.enqueuePollConcurrently(
            targets: targets,
            dispatch: dispatch,
            source: { .directAPI(provider: $0.provider) },
            fetch: { target in
                if let customEntry = target.customEntry {
                    return try fetchCustomBalance(for: customEntry, apiKey: target.apiKey, runner: runner)
                }
                return try fetchBalance(for: target.provider, apiKey: target.apiKey, runner: runner)
            },
            completion: completion
        )
    }
}

extension DirectAPIBalancePoller {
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

    static func executePostHTTPAsync(
        _ config: DirectAPIPostConfig,
        runner: DirectAPIHTTPTransport.AsyncResponseRunner
    ) async throws -> DirectAPIHTTPResponse {
        let request = makeAuthorizedPostRequest(config)
        return try await QuotaPollingSupport.executeMappedRequestAsync(request, runner: runner)
    }

    static func executeHTTPAsync(
        url: URL,
        apiKey: String,
        timeout: TimeInterval,
        additionalHeaders: [String: String] = [:],
        httpShouldHandleCookies: Bool? = nil,
        runner: DirectAPIHTTPTransport.AsyncResponseRunner
    ) async throws -> DirectAPIHTTPResponse {
        let request = makeAuthorizedRequest(
            url: url,
            apiKey: apiKey,
            timeout: timeout,
            additionalHeaders: additionalHeaders,
            httpShouldHandleCookies: httpShouldHandleCookies
        )
        return try await QuotaPollingSupport.executeMappedRequestAsync(request, runner: runner)
    }
}
