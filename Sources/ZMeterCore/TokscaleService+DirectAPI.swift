import Foundation

extension TokscaleService {
    var resolvedAsyncDirectAPIRunner: DirectAPIHTTPTransport.AsyncResponseRunner? {
        if let directAPIAsyncResponseRunner {
            return directAPIAsyncResponseRunner
        }
        return DirectAPIHTTPTransport.makeAsyncRunner(from: directAPIResponseRunner)
    }

    func pollDirectAPIBalancesAsync(
        profiles: [AccountProfile],
        customProviders: [CustomProviderEntry] = [],
        ignoreBackoff: Bool = false
    ) async -> [(provider: String, result: Result<[ProviderQuota], Error>)] {
        let pausedDirectProviders = Set(
            profiles
                .filter { $0.isPaused && ($0.credentialSource.isDefaultEnvironment || $0.accountKey == $0.providerKey) }
                .map(\.providerKey)
        )
        return await DirectAPIBalancePoller.pollAllAsync(
            keychain: keychain.nonInteractive,
            environment: environmentProvider(),
            localConfigURL: localConfigURL,
            pausedProviderKeys: pausedDirectProviders,
            customProviders: customProviders,
            runner: resolvedAsyncDirectAPIRunner,
            ghAuthTokenProvider: ghAuthTokenProvider,
            backoffStore: backoffStore,
            ignoreBackoff: ignoreBackoff,
            now: now()
        )
    }

    func enqueueDirectAPIBalances(
        profiles: [AccountProfile],
        customProviders: [CustomProviderEntry] = [],
        ignoreBackoff: Bool = false,
        into group: DispatchGroup,
        on queue: DispatchQueue,
        completion: @escaping ([(provider: String, result: Result<[ProviderQuota], Error>)]) -> Void
    ) {
        let pausedDirectProviders = Set(
            profiles
                .filter { $0.isPaused && ($0.credentialSource.isDefaultEnvironment || $0.accountKey == $0.providerKey) }
                .map(\.providerKey)
        )
        DirectAPIBalancePoller.enqueuePollAll(
            keychain: keychain.nonInteractive,
            environment: environmentProvider(),
            localConfigURL: localConfigURL,
            pausedProviderKeys: pausedDirectProviders,
            customProviders: customProviders,
            queue: queue,
            group: group,
            runner: directAPIResponseRunner,
            ghAuthTokenProvider: ghAuthTokenProvider,
            backoffStore: backoffStore,
            ignoreBackoff: ignoreBackoff,
            now: now(),
            completion: completion
        )
    }

    func pollDirectAPIBalances(
        profiles: [AccountProfile],
        customProviders: [CustomProviderEntry] = [],
        ignoreBackoff: Bool = false,
        queue: DispatchQueue
    ) -> [(provider: String, result: Result<[ProviderQuota], Error>)] {
        let group = DispatchGroup()
        let lock = NSLock()
        var results: [(provider: String, result: Result<[ProviderQuota], Error>)] = []
        enqueueDirectAPIBalances(
            profiles: profiles,
            customProviders: customProviders,
            ignoreBackoff: ignoreBackoff,
            into: group,
            on: queue
        ) { snapshot in
            lock.lock()
            results = snapshot
            lock.unlock()
        }
        group.wait()
        return results
    }

    func runHTTPProviderProbeAsync(
        endpoint: ProviderConnectionProbeEndpoint,
        apiKey: String,
        source: APIKeySource
    ) async -> Result<ProviderConnectionProbeResult, Error> {
        if let asyncRunner = resolvedAsyncDirectAPIRunner {
            return await ProviderConnectionProbe.probeAsync(
                endpoint: endpoint,
                apiKey: apiKey,
                source: source,
                runner: asyncRunner
            )
        }
        if let connectionProbeRunner {
            let request = ProviderConnectionProbe.makeRequest(for: endpoint, apiKey: apiKey)
            do {
                let statusCode = try connectionProbeRunner(request)
                return ProviderConnectionProbe.evaluateHTTPStatus(
                    statusCode,
                    providerKey: endpoint.providerKey,
                    source: source
                )
            } catch {
                return .failure(ProviderConnectionProbe.mapToConnectionError(error))
            }
        }
        return await ProviderConnectionProbe.probeAsync(endpoint: endpoint, apiKey: apiKey, source: source)
    }

    func runHTTPProviderProbe(
        endpoint: ProviderConnectionProbeEndpoint,
        apiKey: String,
        source: APIKeySource
    ) -> Result<ProviderConnectionProbeResult, Error> {
        if let directAPIResponseRunner {
            return ProviderConnectionProbe.probe(
                endpoint: endpoint,
                apiKey: apiKey,
                source: source,
                runner: directAPIResponseRunner
            )
        }
        if let connectionProbeRunner {
            let request = ProviderConnectionProbe.makeRequest(for: endpoint, apiKey: apiKey)
            do {
                let statusCode = try connectionProbeRunner(request)
                return ProviderConnectionProbe.evaluateHTTPStatus(
                    statusCode,
                    providerKey: endpoint.providerKey,
                    source: source
                )
            } catch {
                return .failure(ProviderConnectionProbe.mapToConnectionError(error))
            }
        }
        return ProviderConnectionProbe.probe(endpoint: endpoint, apiKey: apiKey, source: source)
    }

    func runCustomEndpointProbeAsync(
        providerKey: String,
        displayName: String?,
        endpoint: CustomProviderEndpointConfig,
        apiKey: String,
        source: APIKeySource
    ) async -> Result<ProviderConnectionProbeResult, Error> {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            return .failure(ProviderConnectionTestError.missingCredential)
        }
        let resolvedDescriptor = ProviderCredentialRegistry.resolvedDescriptor(for: providerKey)
        ZMeterLogger.registerSensitiveValue(trimmedKey, forKey: "\(resolvedDescriptor.keychainAccount).custom-probe")
        let entry = CustomProviderEntry(
            key: providerKey,
            displayName: displayName ?? providerKey,
            endpoint: endpoint
        )
        do {
            let quota = try await DirectAPIBalancePoller.fetchCustomBalanceAsync(
                for: entry,
                endpoint: endpoint,
                apiKey: trimmedKey,
                runner: resolvedAsyncDirectAPIRunner
            )
            return .success(ProviderConnectionProbeResult(
                providerKey: entry.key,
                source: source,
                status: .connectedWithQuota,
                quotas: [quota]
            ))
        } catch {
            return .failure(DirectAPIHTTPTransport.mapTransportError(error))
        }
    }

    func runCustomEndpointProbe(
        providerKey: String,
        displayName: String?,
        endpoint: CustomProviderEndpointConfig,
        apiKey: String,
        source: APIKeySource
    ) -> Result<ProviderConnectionProbeResult, Error> {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            return .failure(ProviderConnectionTestError.missingCredential)
        }
        let resolvedDescriptor = ProviderCredentialRegistry.resolvedDescriptor(for: providerKey)
        ZMeterLogger.registerSensitiveValue(trimmedKey, forKey: "\(resolvedDescriptor.keychainAccount).custom-probe")
        let entry = CustomProviderEntry(
            key: providerKey,
            displayName: displayName ?? providerKey,
            endpoint: endpoint
        )
        do {
            let quota = try DirectAPIBalancePoller.fetchCustomBalance(
                for: entry,
                endpoint: endpoint,
                apiKey: trimmedKey,
                runner: directAPIResponseRunner
            )
            return .success(ProviderConnectionProbeResult(
                providerKey: entry.key,
                source: source,
                status: .connectedWithQuota,
                quotas: [quota]
            ))
        } catch {
            return .failure(DirectAPIHTTPTransport.mapTransportError(error))
        }
    }

    func runDraftProviderConnectionProbeAsync(
        providerKey: String,
        rawOverrideKey: String,
        customEndpoint: CustomProviderEndpointConfig? = nil,
        customDisplayName: String? = nil
    ) async -> Result<ProviderConnectionProbeResult, Error> {
        let overrideKey = rawOverrideKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !overrideKey.isEmpty else {
            return .failure(ProviderConnectionTestError.missingCredential)
        }

        let resolvedDescriptor = ProviderCredentialRegistry.resolvedDescriptor(for: providerKey)
        ZMeterLogger.registerSensitiveValue(overrideKey, forKey: "\(resolvedDescriptor.keychainAccount).draft-probe")

        if let customEndpoint {
            return await runCustomEndpointProbeAsync(
                providerKey: providerKey,
                displayName: customDisplayName,
                endpoint: customEndpoint,
                apiKey: overrideKey,
                source: .none
            )
        }

        if let builtInDescriptor = ProviderCredentialRegistry.descriptor(for: providerKey) {
            var extraEnv: [String: String] = [:]
            for envVar in builtInDescriptor.environmentVariables {
                extraEnv[envVar] = overrideKey
            }
            return runIsolatedBuiltInProbe(
                providerKey: providerKey,
                source: .none,
                extraEnv: extraEnv
            )
        }

        if let endpoint = ProviderConnectionProbe.endpoint(for: providerKey) {
            return await runHTTPProviderProbeAsync(
                endpoint: endpoint,
                apiKey: overrideKey,
                source: .none
            )
        }

        return .success(ProviderConnectionProbeResult(
            providerKey: providerKey,
            source: .none,
            status: .credentialVerifiedNoEndpoint
        ))
    }

    func runDraftProviderConnectionProbe(
        providerKey: String,
        rawOverrideKey: String,
        customEndpoint: CustomProviderEndpointConfig? = nil,
        customDisplayName: String? = nil
    ) -> Result<ProviderConnectionProbeResult, Error> {
        let overrideKey = rawOverrideKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !overrideKey.isEmpty else {
            return .failure(ProviderConnectionTestError.missingCredential)
        }

        let resolvedDescriptor = ProviderCredentialRegistry.resolvedDescriptor(for: providerKey)
        ZMeterLogger.registerSensitiveValue(overrideKey, forKey: "\(resolvedDescriptor.keychainAccount).draft-probe")

        if let customEndpoint {
            return runCustomEndpointProbe(
                providerKey: providerKey,
                displayName: customDisplayName,
                endpoint: customEndpoint,
                apiKey: overrideKey,
                source: .none
            )
        }

        if DirectAPIBalancePoller.supports(providerKey: providerKey),
           let endpoint = ProviderConnectionProbe.endpoint(for: providerKey)
        {
            return runHTTPProviderProbe(
                endpoint: endpoint,
                apiKey: overrideKey,
                source: .none
            )
        }

        if providerKey == "cursor" {
            return runCursorTokenProbe(token: overrideKey, source: .none)
        }

        if let builtInDescriptor = ProviderCredentialRegistry.descriptor(for: providerKey) {
            var extraEnv: [String: String] = [:]
            for envVar in builtInDescriptor.environmentVariables {
                extraEnv[envVar] = overrideKey
            }
            return runIsolatedBuiltInProbe(
                providerKey: providerKey,
                source: .none,
                extraEnv: extraEnv
            )
        }

        if let endpoint = ProviderConnectionProbe.endpoint(for: providerKey) {
            return runHTTPProviderProbe(
                endpoint: endpoint,
                apiKey: overrideKey,
                source: .none
            )
        }

        return .success(ProviderConnectionProbeResult(
            providerKey: providerKey,
            source: .none,
            status: .credentialVerifiedNoEndpoint
        ))
    }

    func runCursorTokenProbe(
        token: String,
        source: APIKeySource
    ) -> Result<ProviderConnectionProbeResult, Error> {
        let credential: WebSessionCredential = source == .localConfig
            ? .localToken(token)
            : .sessionKey(token)
        return ProviderConnectionProbe.probeWebSession(
            providerKey: "cursor",
            credential: credential,
            runner: directAPIResponseRunner
        ).map { result in
            ProviderConnectionProbeResult(
                providerKey: result.providerKey,
                source: source,
                status: result.status,
                quotas: result.quotas
            )
        }
    }

    func runIsolatedBuiltInProbe(
        providerKey: String,
        source: APIKeySource,
        extraEnv: [String: String]
    ) -> Result<ProviderConnectionProbeResult, Error> {
        do {
            let output = try run(["usage", "--json"], extraEnvironment: extraEnv, timeout: 15)
            let trimmed = trimmingLeadingNoise(output)
            guard let entries = try? JSONDecoder().decode([UsageEntry].self, from: trimmed) else {
                throw TokscaleError.invalidOutput
            }
            let matched = QuotaParser.buildAll(from: entries)
                .filter { ProviderCatalog.normalizeProviderKey($0.canonicalKey) == providerKey }
            let status: ProviderConnectionProbeResult.Status = matched.isEmpty
                ? .connectedWithoutQuota
                : .connectedWithQuota
            return .success(ProviderConnectionProbeResult(
                providerKey: providerKey,
                source: source,
                status: status,
                quotas: matched
            ))
        } catch {
            return .failure(error)
        }
    }
}
