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

    /// Resolves credentials for all supported direct API providers and configured custom providers,
    /// then polls them concurrently using bounded Swift structured concurrency without blocking GCD worker threads.
    static func pollAllAsync(
        keychain: APIKeyStoring,
        environment: [String: String],
        localConfigURL: URL,
        pausedProviderKeys: Set<String> = [],
        customProviders: [CustomProviderEntry] = [],
        maxConcurrency: Int = defaultMaxConcurrency,
        runner: DirectAPIHTTPTransport.AsyncResponseRunner? = nil,
        ghAuthTokenProvider: (() -> String?)? = nil,
        backoffStore: QuotaBackoffStore? = nil,
        ignoreBackoff: Bool = false,
        now: Date = Date()
    ) async -> [(provider: String, result: Result<[ProviderQuota], Error>)] {
        let targets = resolvePollTargets(
            keychain: keychain,
            environment: environment,
            localConfigURL: localConfigURL,
            pausedProviderKeys: pausedProviderKeys,
            customProviders: customProviders,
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
                while nextIndex < targets.count, !Task.isCancelled {
                    let index = nextIndex
                    let target = targets[index]
                    nextIndex += 1
                    let source = QuotaSource.directAPI(provider: target.provider)
                    if !ignoreBackoff, let remaining = backoffStore?.remainingBackoff(for: source, at: now) {
                        let skippedError = DirectAPIBalanceError.rateLimited(retryAfter: remaining)
                        slots[index] = (provider: target.provider, result: .failure(skippedError))
                        continue
                    }
                    group.addTask {
                        let outcome = await pollTargetAsync(
                            target,
                            runner: runner,
                            backoffStore: backoffStore,
                            now: now
                        )
                        return (index, target.provider, outcome)
                    }
                    return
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

    private static func pollTargetAsync(
        _ target: PollTarget,
        runner: DirectAPIHTTPTransport.AsyncResponseRunner?,
        backoffStore: QuotaBackoffStore?,
        now: Date
    ) async -> Result<[ProviderQuota], Error> {
        let source = QuotaSource.directAPI(provider: target.provider)
        do {
            try Task.checkCancellation()
            let quota: ProviderQuota = if let customEntry = target.customEntry {
                try await fetchCustomBalanceAsync(for: customEntry, apiKey: target.apiKey, runner: runner)
            } else {
                try await fetchBalanceAsync(for: target.provider, apiKey: target.apiKey, runner: runner)
            }
            backoffStore?.recordSuccess(for: source)
            return .success([quota])
        } catch {
            let mapped = DirectAPIHTTPTransport.mapTransportError(error)
            if case let .rateLimited(retryAfter) = mapped {
                backoffStore?.recordRateLimit(for: source, retryAfter: retryAfter, at: now)
            }
            return .failure(mapped)
        }
    }
}

extension DirectAPIBalancePoller {
    private static func pollSingleTargetSync(
        target: PollTarget,
        runner: DirectAPIHTTPTransport.ResponseRunner?,
        backoffStore: QuotaBackoffStore?,
        ignoreBackoff: Bool,
        now: Date
    ) -> Result<[ProviderQuota], Error> {
        let source = QuotaSource.directAPI(provider: target.provider)
        if !ignoreBackoff, let remaining = backoffStore?.remainingBackoff(for: source, at: now) {
            return .failure(DirectAPIBalanceError.rateLimited(retryAfter: remaining))
        }
        do {
            let quota: ProviderQuota = if let customEntry = target.customEntry {
                try fetchCustomBalance(for: customEntry, apiKey: target.apiKey, runner: runner)
            } else {
                try fetchBalance(for: target.provider, apiKey: target.apiKey, runner: runner)
            }
            backoffStore?.recordSuccess(for: source)
            return .success([quota])
        } catch {
            let mapped = DirectAPIHTTPTransport.mapTransportError(error)
            if case let .rateLimited(retryAfter) = mapped {
                backoffStore?.recordRateLimit(for: source, retryAfter: retryAfter, at: now)
            }
            return .failure(mapped)
        }
    }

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
        backoffStore: QuotaBackoffStore? = nil,
        ignoreBackoff: Bool = false,
        now: Date = Date(),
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
                    let outcome = pollSingleTargetSync(
                        target: target,
                        runner: runner,
                        backoffStore: backoffStore,
                        ignoreBackoff: ignoreBackoff,
                        now: now
                    )
                    collector.set(index: index, value: (provider: target.provider, result: outcome))
                }
                if let snapshot = collector.completeWorker() {
                    completion(snapshot)
                }
            }
        }
    }

    private final class PollResultCollector: @unchecked Sendable {
        private let lock = NSLock()
        private let targetCount: Int
        private var nextIndex = 0
        private var remainingWorkers: Int
        private var slots: [(provider: String, result: Result<[ProviderQuota], Error>)?]

        init(count: Int, workerCount: Int) {
            targetCount = count
            remainingWorkers = workerCount
            slots = Array(repeating: nil, count: count)
        }

        func nextTargetIndex() -> Int? {
            lock.lock()
            defer { lock.unlock() }
            guard nextIndex < targetCount else { return nil }
            let index = nextIndex
            nextIndex += 1
            return index
        }

        func set(index: Int, value: (provider: String, result: Result<[ProviderQuota], Error>)) {
            lock.lock()
            slots[index] = value
            lock.unlock()
        }

        func completeWorker() -> [(provider: String, result: Result<[ProviderQuota], Error>)]? {
            lock.lock()
            defer { lock.unlock() }
            remainingWorkers -= 1
            guard remainingWorkers == 0 else { return nil }
            return slots.compactMap { $0 }
        }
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
