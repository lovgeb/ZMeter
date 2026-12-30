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
            runner: directAPIResponseRunner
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
}
