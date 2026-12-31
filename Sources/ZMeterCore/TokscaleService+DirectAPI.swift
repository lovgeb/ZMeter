import Foundation

extension TokscaleService {
    func pollDirectAPIBalances(
        profiles: [AccountProfile],
        queue: DispatchQueue
    ) -> [(provider: String, result: Result<[ProviderQuota], Error>)] {
        let pausedDirectProviders = Set(
            profiles
                .filter { $0.isPaused && ($0.credentialSource.isDefaultEnvironment || $0.accountKey == $0.providerKey) }
                .map(\.providerKey)
        )
        return DirectAPIBalancePoller.pollAll(
            keychain: keychain,
            environment: environmentProvider(),
            localConfigURL: localConfigURL,
            pausedProviderKeys: pausedDirectProviders,
            queue: queue,
            runner: directAPIResponseRunner,
            ghAuthTokenProvider: ghAuthTokenProvider
        )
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

    func runDraftProviderConnectionProbe(
        providerKey: String,
        rawOverrideKey: String
    ) -> Result<ProviderConnectionProbeResult, Error> {
        let overrideKey = rawOverrideKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !overrideKey.isEmpty else {
            return .failure(ProviderConnectionTestError.missingCredential)
        }

        let resolvedDescriptor = ProviderCredentialRegistry.resolvedDescriptor(for: providerKey)
        ZMeterLogger.registerSensitiveValue(overrideKey, forKey: "\(resolvedDescriptor.keychainAccount).draft-probe")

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
