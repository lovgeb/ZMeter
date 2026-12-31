import Foundation

extension TokscaleService {
    func runEnabledExtensions(
        queue: DispatchQueue
    ) -> [(id: String, result: Result<[ProviderQuota], Error>)] {
        let group = DispatchGroup()
        let lock = NSLock()
        var results: [(id: String, result: Result<[ProviderQuota], Error>)] = []
        enqueueEnabledExtensions(into: group, on: queue) { outcomes in
            lock.lock()
            results = outcomes
            lock.unlock()
        }
        group.wait()
        return results
    }

    func pollActiveProfiles(
        _ profiles: [AccountProfile],
        group: DispatchGroup,
        queue: DispatchQueue
    ) -> (tokscale: [ProviderQuota], omp: [ProviderQuota]) {
        let localGroup = DispatchGroup()
        let lock = NSLock()
        var tokQuotas: [ProviderQuota] = []
        var ompQuotas: [ProviderQuota] = []
        enqueueActiveProfiles(profiles, into: localGroup, on: queue) { tok, omp in
            lock.lock()
            tokQuotas = tok
            ompQuotas = omp
            lock.unlock()
        }
        localGroup.wait()
        _ = group
        return (tokQuotas, ompQuotas)
    }

    func pollSingleProfile(
        _ profile: AccountProfile,
        extraEnv: [String: String]
    ) -> (tokscale: [ProviderQuota], omp: [ProviderQuota]) {
        let currentTime = now()
        let preferred = profileBackendCache.backend(for: profile, now: currentTime) ?? .tokscale

        switch preferred {
        case .tokscale:
            let tokMatched = pollProfileTokscale(profile: profile, extraEnv: extraEnv)
            if tokMatched.contains(where: \.hasWindowQuota) {
                profileBackendCache.store(.tokscale, for: profile, now: currentTime)
                return (tokMatched, [])
            }
            let ompMatched = pollProfileOmpFallback(profile: profile, extraEnv: extraEnv)
            if ompMatched.contains(where: \.hasWindowQuota) {
                profileBackendCache.store(.omp, for: profile, now: currentTime)
            } else {
                profileBackendCache.invalidate(profileID: profile.id)
            }
            return (tokMatched, ompMatched)

        case .omp:
            let ompMatched = pollProfileOmpFallback(profile: profile, extraEnv: extraEnv)
            if ompMatched.contains(where: \.hasWindowQuota) {
                profileBackendCache.store(.omp, for: profile, now: currentTime)
                return ([], ompMatched)
            }
            profileBackendCache.invalidate(profileID: profile.id)
            let tokMatched = pollProfileTokscale(profile: profile, extraEnv: extraEnv)
            if tokMatched.contains(where: \.hasWindowQuota) {
                profileBackendCache.store(.tokscale, for: profile, now: currentTime)
            }
            return (tokMatched, ompMatched)
        }
    }

    private func pollProfileTokscale(
        profile: AccountProfile,
        extraEnv: [String: String]
    ) -> [ProviderQuota] {
        guard let output = try? run(["usage", "--json"], extraEnvironment: extraEnv, timeout: 15) else {
            return []
        }
        let trimmed = trimmingLeadingNoise(output)
        guard let entries = try? JSONDecoder().decode([UsageEntry].self, from: trimmed) else {
            return []
        }
        return QuotaParser.buildAll(from: entries)
            .filter { $0.canonicalKey == profile.providerKey }
            .map { $0.withAccount(profile: profile) }
    }

    func pollProfileOmpFallback(profile: AccountProfile, extraEnv: [String: String]) -> [ProviderQuota] {
        guard AccountProfile.supportsConfigDirectory(for: profile.providerKey),
              let ompBinary = resolveBinary(for: .omp) else { return [] }
        let result = fetchCLIQuota(
            tool: .omp,
            binary: ompBinary,
            extraEnvironment: extraEnv,
            parse: { try OmpUsageParser.parse(data: $0) }
        )
        guard case let .success(parsed) = result else { return [] }
        return parsed.quotas
            .filter { $0.canonicalKey == profile.providerKey }
            .map { $0.withAccount(profile: profile) }
    }

    static func mergeTokscaleResult(
        _ baseResult: Result<[ProviderQuota], Error>,
        profileQuotas: [ProviderQuota]
    ) -> Result<[ProviderQuota], Error> {
        switch baseResult {
        case let .success(base):
            return .success(base + profileQuotas)
        case let .failure(error):
            if profileQuotas.isEmpty {
                return .failure(error)
            }
            return .success(profileQuotas)
        }
    }

    static func mergeOmpResult(
        _ baseResult: Result<OmpUsageParser.ParsedResult, TokscaleError>?,
        profileQuotas: [ProviderQuota]
    ) -> Result<OmpUsageParser.ParsedResult, TokscaleError>? {
        switch baseResult {
        case let .some(.success(parsed)):
            return .success(OmpUsageParser.ParsedResult(
                quotas: parsed.quotas + profileQuotas,
                unavailableProviders: parsed.unavailableProviders
            ))
        case let .some(.failure(error)):
            if profileQuotas.isEmpty {
                return .failure(error)
            }
            return .success(OmpUsageParser.ParsedResult(quotas: profileQuotas, unavailableProviders: []))
        case .none:
            if profileQuotas.isEmpty {
                return nil
            }
            return .success(OmpUsageParser.ParsedResult(quotas: profileQuotas, unavailableProviders: []))
        }
    }
}
