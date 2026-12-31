import Foundation

public extension TokscaleService {
    func extraEnvironment(
        for profile: AccountProfile,
        interactionMode: KeychainInteractionMode = .interactive
    ) -> [String: String]? {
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
            let activeKeychain = interactionMode == .backgroundNonInteractive ? keychain.nonInteractive : keychain
            guard !slot.isEmpty, let key = activeKeychain.readKey(account: slot), !key.isEmpty else { return nil }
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
            let resolvedKey = resolveAPIKeyWithSource(
                forProvider: "z.ai",
                interactionMode: .backgroundNonInteractive
            )
            let keyState = resolveAPIKeyState(
                forProvider: "z.ai",
                resolvedSource: resolvedKey.source,
                interactionMode: .backgroundNonInteractive
            )
            let extraEnv = resolvedDefaultTokscaleEnvironment(apiKey: resolvedKey.key)
            let concurrent = DispatchQueue.global(qos: .utility)
            let fetched = runConcurrentQuotaSources(profiles: profiles, extraEnv: extraEnv, queue: concurrent)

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

    func testProfileQuota(
        _ profile: AccountProfile,
        completion: @escaping (Result<[ProviderQuota], Error>) -> Void
    ) {
        quotaQueue.async { [self] in
            if let validationError = validateProfileForQuotaTest(profile) {
                completion(.failure(validationError))
                return
            }
            if let account = profile.credentialSource.keychainAccount {
                keychain.clearDenialCooldown(account: account)
            }
            guard let profileEnv = extraEnvironment(for: profile, interactionMode: .interactive) else {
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
                completion(runDraftProviderConnectionProbe(
                    providerKey: targetKey,
                    rawOverrideKey: overrideAPIKey
                ))
                return
            }
            let descriptor = ProviderCredentialRegistry.resolvedDescriptor(for: targetKey)
            keychain.clearDenialCooldown(account: descriptor.keychainAccount)
            keychain.clearDenialCooldown(account: descriptor.oauthKeychainAccount)
            keychain.clearDenialCooldown(account: descriptor.sessionKeychainAccount)
            if let webSource = webSessionSource(for: authMode) {
                completion(runWebSessionProbe(providerKey: targetKey, source: webSource))
                return
            }
            let resolved = resolveEnvironmentForProbe(targetKey: targetKey, authMode: authMode)
            guard let apiKey = resolved.key, !apiKey.isEmpty, resolved.source != .none else {
                completion(.failure(ProviderConnectionTestError.missingCredential))
                return
            }
            if resolved.source.isWebSessionBacked {
                completion(runWebSessionProbe(providerKey: targetKey, source: resolved.source))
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
                completion(runHTTPProviderProbe(endpoint: endpoint, apiKey: apiKey, source: resolved.source))
                return
            }
            completion(.success(ProviderConnectionProbeResult(
                providerKey: targetKey,
                source: resolved.source,
                status: .credentialVerifiedNoEndpoint
            )))
        }
    }
}

private extension TokscaleService {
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
                localConfigURL: localConfigURL
            )
        }
        return ProviderCredentialRegistry.resolvedEnvironment(
            for: targetKey,
            keychain: keychain,
            environment: environmentProvider(),
            localConfigURL: localConfigURL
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
            keychain: keychain.nonInteractive,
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
        let enabledExtensions = extensionHost.discoverExtensions().filter { $0.isValid && $0.isEnabled }
        guard !enabledExtensions.isEmpty else { return [] }
        let extensionLock = NSLock()
        var extensionSlots = [(id: String, result: Result<[ProviderQuota], Error>)?](
            repeating: nil,
            count: enabledExtensions.count
        )
        let innerGroup = DispatchGroup()
        for (index, ext) in enabledExtensions.enumerated() {
            innerGroup.enter()
            queue.async { [self] in
                defer { innerGroup.leave() }
                let outcome = executeExtension(ext)
                extensionLock.lock()
                extensionSlots[index] = (id: ext.id, result: outcome)
                extensionLock.unlock()
            }
        }
        innerGroup.wait()
        return extensionSlots.compactMap { $0 }
    }

    func pollActiveProfiles(
        _ profiles: [AccountProfile],
        group: DispatchGroup,
        queue: DispatchQueue
    ) -> (tokscale: [ProviderQuota], omp: [ProviderQuota]) {
        let activeProfiles = profiles.filter { !$0.isPaused && !$0.credentialSource.isDefaultEnvironment }
        guard !activeProfiles.isEmpty else { return ([], []) }

        let lock = NSLock()
        let semaphore = DispatchSemaphore(value: Self.maxProfileQuotaConcurrency)
        var tokQuotas: [ProviderQuota] = []
        var ompQuotas: [ProviderQuota] = []
        let innerGroup = DispatchGroup()

        for profile in activeProfiles {
            guard let profileEnv = extraEnvironment(
                for: profile,
                interactionMode: .backgroundNonInteractive
            ) else { continue }
            innerGroup.enter()
            queue.async { [self] in
                semaphore.wait()
                defer {
                    semaphore.signal()
                    innerGroup.leave()
                }
                let (tok, omp) = pollSingleProfile(profile, extraEnv: profileEnv)
                if !tok.isEmpty || !omp.isEmpty {
                    lock.lock()
                    tokQuotas.append(contentsOf: tok)
                    ompQuotas.append(contentsOf: omp)
                    lock.unlock()
                }
            }
        }

        innerGroup.wait()
        _ = group
        return (tokQuotas, ompQuotas)
    }

    func pollSingleProfile(
        _ profile: AccountProfile,
        extraEnv: [String: String]
    ) -> (tokscale: [ProviderQuota], omp: [ProviderQuota]) {
        var tokMatched: [ProviderQuota] = []
        if let output = try? run(["usage", "--json"], extraEnvironment: extraEnv, timeout: 15) {
            let trimmed = trimmingLeadingNoise(output)
            if let entries = try? JSONDecoder().decode([UsageEntry].self, from: trimmed) {
                tokMatched = QuotaParser.buildAll(from: entries)
                    .filter { $0.canonicalKey == profile.providerKey }
                    .map { $0.withAccount(profile: profile) }
            }
        }
        var ompMatched: [ProviderQuota] = []
        if !tokMatched.contains(where: \.hasWindowQuota) {
            ompMatched = pollProfileOmpFallback(profile: profile, extraEnv: extraEnv)
        }
        return (tokMatched, ompMatched)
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
