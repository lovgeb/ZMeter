import Foundation

extension TokscaleService {
    struct ConcurrentQuotaFetchResults {
        var tokscale: Result<[ProviderQuota], Error> = .failure(TokscaleError.binaryNotFound)
        var omp: Result<OmpUsageParser.ParsedResult, TokscaleError>?
        var agy: Result<ProviderQuota?, TokscaleError>?
        var extensions: [(id: String, result: Result<[ProviderQuota], Error>)] = []
        var directAPI: [(provider: String, result: Result<[ProviderQuota], Error>)] = []
        var webSession: [(provider: String, result: Result<[ProviderQuota], Error>)] = []
        var profileTok: [ProviderQuota] = []
        var profileOmp: [ProviderQuota] = []
    }

    private final class QuotaResultsCollector: @unchecked Sendable {
        private let lock = NSLock()
        private var results = ConcurrentQuotaFetchResults()

        func update(_ mutation: (inout ConcurrentQuotaFetchResults) -> Void) {
            lock.lock()
            mutation(&results)
            lock.unlock()
        }

        func snapshot() -> ConcurrentQuotaFetchResults {
            lock.lock()
            defer { lock.unlock() }
            return results
        }
    }

    func runConcurrentQuotaSources(
        profiles: [AccountProfile],
        customProviders: [CustomProviderEntry] = [],
        extraEnv: [String: String],
        ignoreBackoff: Bool = false,
        queue: DispatchQueue
    ) -> ConcurrentQuotaFetchResults {
        let group = DispatchGroup()
        let collector = QuotaResultsCollector()

        enqueueBaseCLIQuotaSources(extraEnv: extraEnv, into: group, on: queue, collector: collector)
        enqueueSecondaryQuotaSources(
            profiles: profiles,
            customProviders: customProviders,
            ignoreBackoff: ignoreBackoff,
            into: group,
            on: queue,
            collector: collector
        )

        group.wait()
        return collector.snapshot()
    }

    private func enqueueBaseCLIQuotaSources(
        extraEnv: [String: String],
        into group: DispatchGroup,
        on queue: DispatchQueue,
        collector: QuotaResultsCollector
    ) {
        group.enter()
        queue.async { [self] in
            defer { group.leave() }
            let value = runTokscaleQuota(extraEnvironment: extraEnv)
            collector.update { $0.tokscale = value }
        }
        group.enter()
        queue.async { [self] in
            defer { group.leave() }
            let value = runOptionalCLIQuota(tool: .omp) { try OmpUsageParser.parse(data: $0) }
            collector.update { $0.omp = value }
        }
        group.enter()
        queue.async { [self] in
            defer { group.leave() }
            let value = runOptionalCLIQuota(tool: .agy) { try AgyUsageParser.parse(data: $0) }
            collector.update { $0.agy = value }
        }
    }

    private func enqueueSecondaryQuotaSources(
        profiles: [AccountProfile],
        customProviders: [CustomProviderEntry] = [],
        ignoreBackoff: Bool,
        into group: DispatchGroup,
        on queue: DispatchQueue,
        collector: QuotaResultsCollector
    ) {
        group.enter()
        queue.async { [self] in
            defer { group.leave() }
            enqueueEnabledExtensions(into: group, on: queue) { value in
                collector.update { $0.extensions = value }
            }
        }
        group.enter()
        queue.async { [self] in
            defer { group.leave() }
            enqueueDirectAPIBalances(
                profiles: profiles,
                customProviders: customProviders,
                ignoreBackoff: ignoreBackoff,
                into: group,
                on: queue
            ) { value in
                collector.update { $0.directAPI = value }
            }
        }
        group.enter()
        queue.async { [self] in
            defer { group.leave() }
            enqueueWebSessionQuotas(
                profiles: profiles,
                ignoreBackoff: ignoreBackoff,
                into: group,
                on: queue
            ) { value in
                collector.update { $0.webSession = value }
            }
        }
        group.enter()
        queue.async { [self] in
            defer { group.leave() }
            enqueueActiveProfiles(profiles, into: group, on: queue) { profileTok, profileOmp in
                collector.update {
                    $0.profileTok = profileTok
                    $0.profileOmp = profileOmp
                }
            }
        }
    }

    func enqueueWebSessionQuotas(
        profiles: [AccountProfile],
        ignoreBackoff: Bool = false,
        into group: DispatchGroup,
        on queue: DispatchQueue,
        completion: @escaping ([(provider: String, result: Result<[ProviderQuota], Error>)]) -> Void
    ) {
        let pausedProviders = Set(
            profiles
                .filter { $0.isPaused && ($0.credentialSource.isDefaultEnvironment || $0.accountKey == $0.providerKey) }
                .map(\.providerKey)
        )
        WebSessionQuotaPoller.enqueuePollAll(
            keychain: keychain,
            pausedProviderKeys: pausedProviders,
            queue: queue,
            group: group,
            runner: directAPIResponseRunner,
            cursorStateDBURL: cursorStateDBURL,
            backoffStore: backoffStore,
            ignoreBackoff: ignoreBackoff,
            now: now(),
            completion: completion
        )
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
        async let extensions = runEnabledExtensionsAsync(on: queue)
        async let profileResults = pollActiveProfilesAsync(profiles, on: queue)
        async let directAPI = pollDirectAPIBalancesAsync(
            profiles: profiles,
            customProviders: customProviders,
            ignoreBackoff: ignoreBackoff
        )
        async let webSession = pollWebSessionQuotasAsync(profiles: profiles, ignoreBackoff: ignoreBackoff)

        let (profileTok, profileOmp) = await profileResults
        return await ConcurrentQuotaFetchResults(
            tokscale: tokscale,
            omp: omp,
            agy: agy,
            extensions: extensions,
            directAPI: directAPI,
            webSession: webSession,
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

    private func runOnDispatchQueue<T>(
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
