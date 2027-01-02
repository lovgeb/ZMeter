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
        customProviders: [CustomProviderEntry] = [],
        customProviderEnvVars: [String: String] = [:],
        ignoreBackoff: Bool = false,
        completion: @escaping (Result<QuotaFetchResult, Error>) -> Void
    ) {
        fetchQuota(
            profiles: profiles,
            customProviders: customProviders,
            customProviderEnvVars: customProviderEnvVars,
            ignoreBackoff: ignoreBackoff
        ) { result, _ in
            completion(result)
        }
    }

    func fetchQuota(
        profiles: [AccountProfile] = [],
        customProviders: [CustomProviderEntry] = [],
        customProviderEnvVars: [String: String] = [:],
        ignoreBackoff: Bool = false,
        completion: @escaping (Result<QuotaFetchResult, Error>, APIKeyState) -> Void
    ) {
        quotaQueue.async { [self] in
            if ignoreBackoff {
                invalidateLocalCredentialCaches()
            }
            keychain.preloadCache()
            let resolvedKey = resolveAPIKeyWithSource(
                forProvider: "z.ai",
                interactionMode: .backgroundNonInteractive
            )
            let keyState = resolveAPIKeyState(
                forProvider: "z.ai",
                resolvedSource: resolvedKey.source,
                interactionMode: .backgroundNonInteractive
            )
            let mergedCustomEnvVars = Self.mergedCustomProviderEnvVars(
                customProviders: customProviders,
                customProviderEnvVars: customProviderEnvVars
            )
            let extraEnv = resolvedDefaultTokscaleEnvironment(
                apiKey: resolvedKey.key,
                customProviderEnvVars: mergedCustomEnvVars
            )
            Task(priority: .utility) { [self] in
                let fetched = await runConcurrentQuotaSourcesAsync(
                    profiles: profiles,
                    customProviders: customProviders,
                    extraEnv: extraEnv,
                    ignoreBackoff: ignoreBackoff,
                    queue: quotaWorkerQueue
                )

                let assembled = Self.assembleQuotaResult(
                    tokscaleResult: Self.mergeTokscaleResult(fetched.tokscale, profileQuotas: fetched.profileTok),
                    ompResult: Self.mergeOmpResult(fetched.omp, profileQuotas: fetched.profileOmp),
                    agyResult: fetched.agy,
                    ampResult: fetched.amp,
                    extensionResults: fetched.extensions,
                    directAPIResults: fetched.directAPI,
                    webSessionResults: fetched.webSession,
                    localIDEResults: fetched.localIDE,
                    at: now()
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
            quotaWorkerQueue.async { [self] in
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
    }

    func testProviderConnection(
        forProvider rawProviderKey: String,
        authMode: ProviderAuthMode? = nil,
        overrideAPIKey: String? = nil,
        customEndpoint: CustomProviderEndpointConfig? = nil,
        customDisplayName: String? = nil,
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
                        rawOverrideKey: overrideAPIKey,
                        customEndpoint: customEndpoint,
                        customDisplayName: customDisplayName
                    ))
                }
                return
            }
            let descriptor = ProviderCredentialRegistry.resolvedDescriptor(for: targetKey)
            if descriptor.supportsLocalIDEQuota {
                quotaWorkerQueue.async { [self] in
                    completion(runLocalIDEProbe(providerKey: targetKey))
                }
                return
            }
            keychain.clearDenialCooldown(account: descriptor.keychainAccount)
            keychain.clearDenialCooldown(account: KeychainStore.providerOAuthAccount(for: descriptor.canonicalKey))
            keychain.clearDenialCooldown(account: descriptor.sessionKeychainAccount)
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
                customEndpoint: customEndpoint,
                customDisplayName: customDisplayName,
                completion: completion
            )
        }
    }
}

extension TokscaleService {
    func dispatchResolvedProviderProbe(
        targetKey: String,
        resolved: ProviderCredentialRegistry.ResolvedProviderEnvironment,
        apiKey: String,
        customEndpoint: CustomProviderEndpointConfig? = nil,
        customDisplayName: String? = nil,
        completion: @escaping (Result<ProviderConnectionProbeResult, Error>) -> Void
    ) {
        if let customEndpoint {
            let entry = CustomProviderEntry(key: targetKey, displayName: customDisplayName ?? targetKey)
            dispatchCustomEndpointProbe(
                entry: entry,
                endpoint: customEndpoint,
                apiKey: apiKey,
                source: resolved.source,
                completion: completion
            )
            return
        }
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
                await completion(runHTTPProviderProbeAsync(endpoint: endpoint, apiKey: apiKey, source: resolved.source))
            }
            return
        }
        if targetKey == "cursor" {
            Task(priority: .utility) { [self] in
                await completion(runCursorTokenProbeAsync(token: apiKey, source: resolved.source))
            }
            return
        }
        if ProviderCredentialRegistry.descriptor(for: targetKey) != nil {
            let env = resolved.environment
            quotaWorkerQueue.async { [self] in
                completion(runIsolatedBuiltInProbe(providerKey: targetKey, source: resolved.source, extraEnv: env))
            }
            return
        }
        if let endpoint = ProviderConnectionProbe.endpoint(for: targetKey) {
            Task(priority: .utility) { [self] in
                await completion(runHTTPProviderProbeAsync(endpoint: endpoint, apiKey: apiKey, source: resolved.source))
            }
            return
        }
        completion(.success(ProviderConnectionProbeResult(
            providerKey: targetKey,
            source: resolved.source,
            status: .credentialVerifiedNoEndpoint
        )))
    }

    func dispatchCustomEndpointProbe(
        entry: CustomProviderEntry,
        endpoint: CustomProviderEndpointConfig,
        apiKey: String,
        source: APIKeySource,
        completion: @escaping (Result<ProviderConnectionProbeResult, Error>) -> Void
    ) {
        Task(priority: .utility) { [self] in
            await completion(runCustomEndpointProbeAsync(
                providerKey: entry.key,
                displayName: entry.displayName,
                endpoint: endpoint,
                apiKey: apiKey,
                source: source
            ))
        }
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
                kiroDatabaseURL: kiroDatabaseURL,
                ghAuthTokenProvider: ghAuthTokenProvider,
                ampSecretsURL: ampSecretsURL
            )
        }
        return ProviderCredentialRegistry.resolvedEnvironment(
            for: targetKey,
            keychain: keychain,
            environment: environmentProvider(),
            localConfigURL: localConfigURL,
            cursorStateDBURL: cursorStateDBURL,
            kiroDatabaseURL: kiroDatabaseURL,
            ghAuthTokenProvider: ghAuthTokenProvider,
            ampSecretsURL: ampSecretsURL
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

    func resolvedDefaultTokscaleEnvironment(
        apiKey: String?,
        customProviderEnvVars: [String: String] = [:]
    ) -> [String: String] {
        guard resolveBinary(for: .tokscale) != nil else {
            return Self.quotaExtraEnvironment(for: apiKey)
        }
        var env = ProviderCredentialRegistry.resolvedTokscaleEnvironment(
            keychain: keychain.nonInteractive,
            environment: environmentProvider(),
            localConfigURL: localConfigURL,
            excludingProvider: "z.ai",
            customProviderEnvVars: customProviderEnvVars
        )
        for (envKey, envValue) in Self.quotaExtraEnvironment(for: apiKey) {
            env[envKey] = envValue
        }
        return env
    }

    static func mergedCustomProviderEnvVars(
        customProviders: [CustomProviderEntry],
        customProviderEnvVars: [String: String]
    ) -> [String: String] {
        var combined = QuotaDisplaySettings.sanitizeCustomProviderEnvVars(
            customProviderEnvVars,
            customProviders: customProviders
        )
        for entry in customProviders {
            guard let clean = entry.sanitized else { continue }
            if let envVar = ProviderEnvironmentVariableValidator.sanitize(clean.environmentVariable) {
                combined[clean.key] = envVar
            }
        }
        return combined
    }
}
