import Foundation

public extension TokscaleService {
    func extraEnvironment(for profile: AccountProfile) -> [String: String]? {
        switch profile.credentialSource {
        case .defaultEnvironment:
            return nil
        case let .configDirectoryPath(rawPath):
            let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let envVar = AccountProfile.configEnvironmentVariable(for: profile.providerKey) else { return nil }
            return [envVar: trimmed]
        case let .keychainSlot(rawSlot):
            let slot = rawSlot.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !slot.isEmpty, let key = keychain.readKey(account: slot), !key.isEmpty else { return nil }
            ZMeterLogger.registerSensitiveValue(key, forKey: slot)
            return ["GLM_API_KEY": key, "ZAI_API_KEY": key]
        }
    }

    func fetchQuota(
        profiles: [AccountProfile] = [],
        completion: @escaping (Result<QuotaFetchResult, Error>) -> Void
    ) {
        fetchQuota(profiles: profiles) { result, _ in
            completion(result)
        }
    }

    func fetchQuota(
        profiles: [AccountProfile] = [],
        completion: @escaping (Result<QuotaFetchResult, Error>, APIKeyState) -> Void
    ) {
        quotaQueue.async { [self] in
            keychain.preloadCache()
            let resolvedKey = resolveAPIKeyWithSource()
            let keyState = APIKeyState(source: resolvedKey.source)
            let extraEnv = resolvedDefaultTokscaleEnvironment(apiKey: resolvedKey.key)
            Task(priority: .utility) { [self] in
                let fetched = await runConcurrentQuotaSourcesAsync(
                    profiles: profiles,
                    extraEnv: extraEnv,
                    queue: quotaWorkerQueue
                )

                let assembled = Self.assembleQuotaResult(
                    tokscaleResult: Self.mergeTokscaleResult(fetched.tokscale, profileQuotas: fetched.profileTok),
                    ompResult: Self.mergeOmpResult(fetched.omp, profileQuotas: fetched.profileOmp),
                    agyResult: fetched.agy,
                    extensionResults: fetched.extensions,
                    directAPIResults: fetched.directAPI,
                    webSessionResults: fetched.webSession
                )
                completion(assembled, keyState)
            }
        }
    }

    func testProfileQuota(
        _ profile: AccountProfile,
        completion: @escaping (Result<[ProviderQuota], Error>) -> Void
    ) {
        quotaQueue.async { [self] in
            profileBackendCache.invalidate(profileID: profile.id)
            if let validationError = validateProfileForQuotaTest(profile) {
                completion(.failure(validationError))
                return
            }
            guard let profileEnv = extraEnvironment(for: profile) else {
                let error: AccountProfileQuotaError = profile.credentialSource.keychainAccount != nil
                    ? .missingAPIKey
                    : .missingConfigFolder(providerKey: profile.providerKey)
                completion(.failure(error))
                return
            }
            do {
                let output = try run(["usage", "--json"], extraEnvironment: profileEnv, timeout: 15)
                let trimmed = trimmingLeadingNoise(output)
                guard let entries = try? JSONDecoder().decode([UsageEntry].self, from: trimmed) else {
                    throw TokscaleError.invalidOutput
                }
                let matched = QuotaParser.buildAll(from: entries)
                    .filter { $0.canonicalKey == profile.providerKey }
                    .map { $0.withAccount(profile: profile) }
                if !matched.isEmpty {
                    completion(.success(matched))
                    return
                }
                let ompMatched = pollProfileOmpFallback(profile: profile, extraEnv: profileEnv)
                completion(.success(ompMatched))
            } catch {
                completion(.failure(error))
            }
        }
    }

    func testProviderConnection(
        forProvider rawProviderKey: String,
        authMode: ProviderAuthMode? = nil,
        overrideAPIKey: String? = nil,
        completion: @escaping (Result<ProviderConnectionProbeResult, Error>) -> Void
    ) {
        quotaQueue.async { [self] in
            let targetKey = ProviderCatalog.normalizeProviderKey(rawProviderKey)
            guard !targetKey.isEmpty else {
                completion(.failure(ProviderConnectionTestError.missingCredential))
                return
            }
            if let overrideAPIKey {
                Task(priority: .utility) { [self] in
                    await completion(runDraftProviderConnectionProbeAsync(
                        providerKey: targetKey,
                        rawOverrideKey: overrideAPIKey
                    ))
                }
                return
            }
            if let webSource = webSessionSource(for: authMode) {
                Task(priority: .utility) { [self] in
                    await completion(runWebSessionProbeAsync(providerKey: targetKey, source: webSource))
                }
                return
            }
            let resolved = resolveEnvironmentForProbe(targetKey: targetKey, authMode: authMode)
            guard let apiKey = resolved.key, !apiKey.isEmpty, resolved.source != .none else {
                completion(.failure(ProviderConnectionTestError.missingCredential))
                return
            }
            dispatchResolvedProviderProbe(
                targetKey: targetKey,
                resolved: resolved,
                apiKey: apiKey,
                completion: completion
            )
        }
    }
}

private extension TokscaleService {
    func dispatchResolvedProviderProbe(
        targetKey: String,
        resolved: ProviderCredentialRegistry.ResolvedProviderEnvironment,
        apiKey: String,
        completion: @escaping (Result<ProviderConnectionProbeResult, Error>) -> Void
    ) {
        if resolved.source.isWebSessionBacked {
            Task(priority: .utility) { [self] in
                await completion(runWebSessionProbeAsync(providerKey: targetKey, source: resolved.source))
            }
            return
        }
        if DirectAPIBalancePoller.supports(providerKey: targetKey),
           let endpoint = ProviderConnectionProbe.endpoint(for: targetKey)
        {
            Task(priority: .utility) { [self] in
                await completion(runHTTPProviderProbeAsync(
                    endpoint: endpoint,
                    apiKey: apiKey,
                    source: resolved.source
                ))
            }
            return
        }
        if targetKey == "cursor" {
            completion(runCursorTokenProbe(token: apiKey, source: resolved.source))
            return
        }
        if ProviderCredentialRegistry.descriptor(for: targetKey) != nil {
            completion(runIsolatedBuiltInProbe(
                providerKey: targetKey,
                source: resolved.source,
                extraEnv: resolved.environment
            ))
            return
        }
        if let endpoint = ProviderConnectionProbe.endpoint(for: targetKey) {
            Task(priority: .utility) { [self] in
                await completion(runHTTPProviderProbeAsync(
                    endpoint: endpoint,
                    apiKey: apiKey,
                    source: resolved.source
                ))
            }
            return
        }
        completion(.success(ProviderConnectionProbeResult(
            providerKey: targetKey,
            source: resolved.source,
            status: .credentialVerifiedNoEndpoint
        )))
    }

    func webSessionSource(for authMode: ProviderAuthMode?) -> APIKeySource? {
        switch authMode {
        case .sessionKey: .sessionKey
        case .browserOAuth: .oauthToken
        case .apiKey, nil: nil
        }
    }

    func resolveEnvironmentForProbe(
        targetKey: String,
        authMode: ProviderAuthMode?
    ) -> ProviderCredentialRegistry.ResolvedProviderEnvironment {
        if authMode == .apiKey {
            return ProviderCredentialRegistry.resolvedAPIKeyEnvironment(
                for: targetKey,
                keychain: keychain,
                environment: environmentProvider(),
                localConfigURL: localConfigURL,
                cursorStateDBURL: cursorStateDBURL,
                ghAuthTokenProvider: ghAuthTokenProvider
            )
        }
        return ProviderCredentialRegistry.resolvedEnvironment(
            for: targetKey,
            keychain: keychain,
            environment: environmentProvider(),
            localConfigURL: localConfigURL,
            cursorStateDBURL: cursorStateDBURL,
            ghAuthTokenProvider: ghAuthTokenProvider
        )
    }

    func validateProfileForQuotaTest(_ profile: AccountProfile) -> AccountProfileQuotaError? {
        switch profile.credentialSource {
        case let .configDirectoryPath(rawPath):
            let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                return .missingConfigFolder(providerKey: profile.providerKey)
            }
            var isDirectory: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: trimmed, isDirectory: &isDirectory)
            guard exists, isDirectory.boolValue else {
                return .configFolderNotFound(providerKey: profile.providerKey)
            }
            guard FileManager.default.isReadableFile(atPath: trimmed) else {
                return .configFolderUnreadable(providerKey: profile.providerKey)
            }
            return nil
        case .keychainSlot:
            return nil
        case .defaultEnvironment:
            return AccountProfile.supportsConfigDirectory(for: profile.providerKey)
                ? .missingConfigFolder(providerKey: profile.providerKey)
                : .missingAPIKey
        }
    }

    func resolvedDefaultTokscaleEnvironment(apiKey: String?) -> [String: String] {
        guard resolveBinary(for: .tokscale) != nil else {
            return Self.quotaExtraEnvironment(for: apiKey)
        }
        var env = ProviderCredentialRegistry.resolvedTokscaleEnvironment(
            keychain: keychain,
            environment: environmentProvider(),
            localConfigURL: localConfigURL,
            excludingProvider: "z.ai"
        )
        for (envKey, envValue) in Self.quotaExtraEnvironment(for: apiKey) {
            env[envKey] = envValue
        }
        return env
    }
}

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
