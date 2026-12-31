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
        case "copilot":
            return try await fetchCopilotQuotaAsync(apiKey: trimmedKey, timeout: timeout, runner: execute)
        case "deepseek":
            return try await fetchDeepSeekBalanceAsync(apiKey: trimmedKey, timeout: timeout, runner: execute)
        case "openrouter":
            return try await fetchOpenRouterBalanceAsync(apiKey: trimmedKey, timeout: timeout, runner: execute)
        default:
            throw DirectAPIBalanceError.invalidURL
        }
    }

    /// Resolves credentials for all supported direct API providers and polls them concurrently
    /// using bounded Swift structured concurrency without blocking GCD worker threads.
    static func pollAllAsync(
        keychain: APIKeyStoring,
        environment: [String: String],
        localConfigURL: URL,
        pausedProviderKeys: Set<String> = [],
        maxConcurrency: Int = defaultMaxConcurrency,
        runner: DirectAPIHTTPTransport.AsyncResponseRunner? = nil,
        ghAuthTokenProvider: (() -> String?)? = nil
    ) async -> [(provider: String, result: Result<[ProviderQuota], Error>)] {
        let targets = resolvePollTargets(
            keychain: keychain,
            environment: environment,
            localConfigURL: localConfigURL,
            pausedProviderKeys: pausedProviderKeys,
            ghAuthTokenProvider: ghAuthTokenProvider
        )
        guard !targets.isEmpty else { return [] }

        let limit = max(1, maxConcurrency)
        var slots: [(provider: String, result: Result<[ProviderQuota], Error>)?] = Array(
            repeating: nil,
            count: targets.count
        )

        await withTaskGroup(of: (Int, String, Result<[ProviderQuota], Error>).self) { group in
            var nextIndex = 0

            func enqueueNext() {
                guard nextIndex < targets.count, !Task.isCancelled else { return }
                let index = nextIndex
                let target = targets[index]
                nextIndex += 1
                group.addTask {
                    let outcome: Result<[ProviderQuota], Error>
                    do {
                        try Task.checkCancellation()
                        let quota = try await fetchBalanceAsync(
                            for: target.provider,
                            apiKey: target.apiKey,
                            runner: runner
                        )
                        outcome = .success([quota])
                    } catch {
                        outcome = .failure(DirectAPIHTTPTransport.mapTransportError(error))
                    }
                    return (index, target.provider, outcome)
                }
            }

            for _ in 0 ..< min(limit, targets.count) {
                enqueueNext()
            }

            for await (index, provider, outcome) in group {
                slots[index] = (provider: provider, result: outcome)
                enqueueNext()
            }
        }

        return slots.compactMap { $0 }
    }
}

extension DirectAPIBalancePoller {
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
        do {
            return try await runner(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw DirectAPIHTTPTransport.mapTransportError(error)
        }
    }
}
