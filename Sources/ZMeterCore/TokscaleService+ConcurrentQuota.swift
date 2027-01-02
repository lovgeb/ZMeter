import Foundation

extension TokscaleService {
    struct ConcurrentQuotaFetchResults {
        var tokscale: Result<[ProviderQuota], Error> = .failure(TokscaleError.binaryNotFound)
        var omp: Result<OmpUsageParser.ParsedResult, TokscaleError>?
        var agy: Result<ProviderQuota?, TokscaleError>?
        var amp: Result<ProviderQuota?, TokscaleError>?
        var extensions: [(id: String, result: Result<[ProviderQuota], Error>)] = []
        var directAPI: [(provider: String, result: Result<[ProviderQuota], Error>)] = []
        var webSession: [(provider: String, result: Result<[ProviderQuota], Error>)] = []
        var localIDE: [(provider: String, result: Result<[ProviderQuota], Error>)] = []
        var profileTok: [ProviderQuota] = []
        var profileOmp: [ProviderQuota] = []
    }

    func runConcurrentQuotaSourcesAsync(
        profiles: [AccountProfile],
        customProviders: [CustomProviderEntry] = [],
        extraEnv: [String: String],
        ignoreBackoff: Bool = false,
        queue: DispatchQueue
    ) async -> ConcurrentQuotaFetchResults {
        async let tokscale = runOnDispatchQueue(queue) { [self] in
            runTokscaleQuota(extraEnvironment: extraEnv)
        }
        async let omp = runOnDispatchQueue(queue) { [self] in
            runOptionalCLIQuota(tool: .omp) { try OmpUsageParser.parse(data: $0) }
        }
        async let agy = runOnDispatchQueue(queue) { [self] in
            runOptionalCLIQuota(tool: .agy) { try AgyUsageParser.parse(data: $0) }
        }
        async let amp = runOnDispatchQueue(queue) { [self] in
            runOptionalCLIQuota(tool: .amp) { data -> ProviderQuota? in
                try AmpUsageParser.parse(data: data)
            }
        }
        async let extensions = runEnabledExtensionsAsync(on: queue)
        async let profileResults = pollActiveProfilesAsync(profiles, on: queue)
        async let directAPI = pollDirectAPIBalancesAsync(
            profiles: profiles,
            customProviders: customProviders,
            ignoreBackoff: ignoreBackoff
        )
        async let webSession = pollWebSessionQuotasAsync(profiles: profiles, ignoreBackoff: ignoreBackoff)
        async let localIDE = runOnDispatchQueue(queue) { [self] in
            pollLocalIDEQuotas()
        }

        let (profileTok, profileOmp) = await profileResults
        return await ConcurrentQuotaFetchResults(
            tokscale: tokscale,
            omp: omp,
            agy: agy,
            amp: amp,
            extensions: extensions,
            directAPI: directAPI,
            webSession: webSession,
            localIDE: localIDE,
            profileTok: profileTok,
            profileOmp: profileOmp
        )
    }

    private func runEnabledExtensionsAsync(
        on queue: DispatchQueue
    ) async -> [(id: String, result: Result<[ProviderQuota], Error>)] {
        await withCheckedContinuation { continuation in
            enqueueEnabledExtensions(into: DispatchGroup(), on: queue) { results in
                continuation.resume(returning: results)
            }
        }
    }

    private func pollActiveProfilesAsync(
        _ profiles: [AccountProfile],
        on queue: DispatchQueue
    ) async -> ([ProviderQuota], [ProviderQuota]) {
        await withCheckedContinuation { continuation in
            enqueueActiveProfiles(profiles, into: DispatchGroup(), on: queue) { tok, omp in
                continuation.resume(returning: (tok, omp))
            }
        }
    }

    func runOnDispatchQueue<T>(
        _ queue: DispatchQueue,
        _ work: @escaping () -> T
    ) async -> T {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: work())
            }
        }
    }
}
