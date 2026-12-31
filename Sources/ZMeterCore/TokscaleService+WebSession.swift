import Foundation

public extension TokscaleService {
    @discardableResult
    func saveSessionKeyToKeychain(_ value: String, forProvider providerKey: String) -> Bool {
        let saved = keychain.saveSessionKey(value, forProvider: providerKey)
        if saved, let cookie = WebSessionQuotaPoller.normalizeCookieHeader(raw: value, providerKey: providerKey) {
            let account = KeychainStore.providerSessionAccount(for: providerKey)
            ZMeterLogger.registerSensitiveValue(cookie, forKey: "\(account).cookie")
        }
        return saved
    }

    func saveSessionKeyToKeychain(
        _ value: String,
        forProvider providerKey: String,
        completion: @escaping (Bool, APIKeyState) -> Void
    ) {
        quotaQueue.async { [self] in
            let saved = saveSessionKeyToKeychain(value, forProvider: providerKey)
            let source = currentAPIKeySource(forProvider: providerKey)
            completion(saved, APIKeyState(source: source, hasKeychainKey: source == .keychain))
        }
    }

    @discardableResult
    func deleteSessionKeyFromKeychain(forProvider providerKey: String) -> Bool {
        let deleted = keychain.deleteSessionKey(forProvider: providerKey)
        if deleted {
            _ = resolveAPIKeyWithSource(forProvider: providerKey)
        }
        return deleted
    }

    func deleteSessionKeyFromKeychain(
        forProvider providerKey: String,
        completion: @escaping (Bool, APIKeyState) -> Void
    ) {
        quotaQueue.async { [self] in
            let deleted = deleteSessionKeyFromKeychain(forProvider: providerKey)
            let source = currentAPIKeySource(forProvider: providerKey)
            completion(deleted, APIKeyState(source: source, hasKeychainKey: source == .keychain))
        }
    }

    @discardableResult
    func saveOAuthTokenToKeychain(_ payload: OAuthTokenPayload, forProvider providerKey: String) -> Bool {
        keychain.saveOAuthToken(payload, forProvider: providerKey)
    }

    func saveOAuthTokenToKeychain(
        _ payload: OAuthTokenPayload,
        forProvider providerKey: String,
        completion: @escaping (Bool, APIKeyState) -> Void
    ) {
        quotaQueue.async { [self] in
            let saved = saveOAuthTokenToKeychain(payload, forProvider: providerKey)
            let source = currentAPIKeySource(forProvider: providerKey)
            completion(saved, APIKeyState(source: source, hasKeychainKey: source == .keychain))
        }
    }

    @discardableResult
    func deleteOAuthTokenFromKeychain(forProvider providerKey: String) -> Bool {
        let deleted = keychain.deleteOAuthToken(forProvider: providerKey)
        if deleted {
            _ = resolveAPIKeyWithSource(forProvider: providerKey)
        }
        return deleted
    }

    func deleteOAuthTokenFromKeychain(
        forProvider providerKey: String,
        completion: @escaping (Bool, APIKeyState) -> Void
    ) {
        quotaQueue.async { [self] in
            let deleted = deleteOAuthTokenFromKeychain(forProvider: providerKey)
            let source = currentAPIKeySource(forProvider: providerKey)
            completion(deleted, APIKeyState(source: source, hasKeychainKey: source == .keychain))
        }
    }

    func exchangeBrowserOAuthCode(
        _ code: String,
        config: BrowserOAuthProviderConfig,
        session: BrowserOAuthSession,
        completion: @escaping (Result<OAuthTokenPayload, Error>) -> Void
    ) {
        Task(priority: .utility) { [self] in
            do {
                let payload = try await BrowserOAuthTokenExchanger.exchangeCodeAsync(
                    code,
                    config: config,
                    session: session,
                    runner: resolvedAsyncDirectAPIRunner
                )
                guard saveOAuthTokenToKeychain(payload, forProvider: config.providerKey) else {
                    completion(.failure(BrowserOAuthError.tokenExchangeFailed(
                        "Failed to save OAuth token to Keychain"
                    )))
                    return
                }
                completion(.success(payload))
            } catch {
                completion(.failure(error))
            }
        }
    }

    func hasSessionKeyInKeychain(forProvider providerKey: String) -> Bool {
        guard ProviderAuthMode.supportsSessionKey(for: providerKey) else { return false }
        return keychain.readSessionKey(forProvider: providerKey) != nil
    }

    func hasOAuthTokenInKeychain(forProvider providerKey: String) -> Bool {
        guard ProviderAuthMode.supportsBrowserOAuth(for: providerKey) else { return false }
        return keychain.readOAuthToken(forProvider: providerKey) != nil
    }

    func keychainPresence(forProvider providerKey: String) -> ProviderKeychainPresence {
        ProviderKeychainPresence(
            hasAPIKey: hasKeychainAPIKey(forProvider: providerKey),
            hasSessionKey: ProviderAuthMode.supportsSessionKey(for: providerKey)
                && hasSessionKeyInKeychain(forProvider: providerKey),
            hasOAuthToken: ProviderAuthMode.supportsBrowserOAuth(for: providerKey)
                && hasOAuthTokenInKeychain(forProvider: providerKey)
        )
    }

    func loadWebSessionKeychainPresence(
        for providerKeys: [String],
        completion: @escaping ([String: ProviderKeychainPresence]) -> Void
    ) {
        credentialQueue.async { [self] in
            keychain.preloadCache()
            var result: [String: ProviderKeychainPresence] = [:]
            for rawKey in providerKeys {
                let key = ProviderCatalog.normalizeProviderKey(rawKey)
                guard !key.isEmpty, result[key] == nil else { continue }
                result[key] = keychainPresence(forProvider: key)
            }
            completion(result)
        }
    }

    func deleteAllProviderCredentialsFromKeychain(
        forProvider providerKey: String,
        completion: @escaping (APIKeyState, ProviderKeychainPresence) -> Void
    ) {
        credentialQueue.async { [self] in
            _ = deleteAPIKeyFromKeychain(forProvider: providerKey)
            _ = deleteSessionKeyFromKeychain(forProvider: providerKey)
            _ = deleteOAuthTokenFromKeychain(forProvider: providerKey)
            let source = currentAPIKeySource(forProvider: providerKey)
            let presence = keychainPresence(forProvider: providerKey)
            completion(APIKeyState(source: source, hasKeychainKey: presence.hasAPIKey), presence)
        }
    }
}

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
        extraEnv: [String: String],
        queue: DispatchQueue
    ) -> ConcurrentQuotaFetchResults {
        let group = DispatchGroup()
        let collector = QuotaResultsCollector()

        enqueueBaseCLIQuotaSources(extraEnv: extraEnv, into: group, on: queue, collector: collector)
        enqueueSecondaryQuotaSources(profiles: profiles, into: group, on: queue, collector: collector)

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
            enqueueDirectAPIBalances(profiles: profiles, into: group, on: queue) { value in
                collector.update { $0.directAPI = value }
            }
        }
        group.enter()
        queue.async { [self] in
            defer { group.leave() }
            enqueueWebSessionQuotas(profiles: profiles, into: group, on: queue) { value in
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
            completion: completion
        )
    }

    func runConcurrentQuotaSourcesAsync(
        profiles: [AccountProfile],
        extraEnv: [String: String],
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
        async let directAPI = pollDirectAPIBalancesAsync(profiles: profiles)
        async let webSession = pollWebSessionQuotasAsync(profiles: profiles)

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

    func pollWebSessionQuotasAsync(
        profiles: [AccountProfile]
    ) async -> [(provider: String, result: Result<[ProviderQuota], Error>)] {
        let pausedProviders = Set(
            profiles
                .filter { $0.isPaused && ($0.credentialSource.isDefaultEnvironment || $0.accountKey == $0.providerKey) }
                .map(\.providerKey)
        )
        return await WebSessionQuotaPoller.pollAllAsync(
            keychain: keychain,
            pausedProviderKeys: pausedProviders,
            runner: resolvedAsyncDirectAPIRunner,
            cursorStateDBURL: cursorStateDBURL
        )
    }

    func pollWebSessionQuotas(
        profiles: [AccountProfile],
        queue: DispatchQueue
    ) -> [(provider: String, result: Result<[ProviderQuota], Error>)] {
        let group = DispatchGroup()
        let lock = NSLock()
        var results: [(provider: String, result: Result<[ProviderQuota], Error>)] = []
        enqueueWebSessionQuotas(profiles: profiles, into: group, on: queue) { snapshot in
            lock.lock()
            results = snapshot
            lock.unlock()
        }
        group.wait()
        return results
    }

    func runWebSessionProbeAsync(
        providerKey: String,
        source: APIKeySource
    ) async -> Result<ProviderConnectionProbeResult, Error> {
        let credential: WebSessionCredential? = switch source {
        case .oauthToken:
            keychain.readOAuthToken(forProvider: providerKey).map { .oauthToken($0) }
        case .sessionKey:
            keychain.readSessionKey(forProvider: providerKey).map { .sessionKey($0) }
                ?? ProviderCredentialRegistry.resolveLocalWebSessionCredential(
                    for: providerKey,
                    cursorStateDBURL: cursorStateDBURL
                )
        default:
            ProviderCredentialRegistry.resolveWebSessionCredential(
                for: providerKey,
                keychain: keychain,
                cursorStateDBURL: cursorStateDBURL
            )
        }
        guard let credential else {
            return .failure(ProviderConnectionTestError.missingCredential)
        }
        do {
            let activeCredential = try await WebSessionQuotaPoller.refreshOAuthCredentialIfNeededAsync(
                for: providerKey,
                credential: credential,
                keychain: keychain,
                runner: resolvedAsyncDirectAPIRunner
            )
            return await ProviderConnectionProbe.probeWebSessionAsync(
                providerKey: providerKey,
                credential: activeCredential,
                runner: resolvedAsyncDirectAPIRunner
            )
        } catch {
            return .failure(ProviderConnectionProbe.mapToConnectionError(error))
        }
    }

    func runWebSessionProbe(
        providerKey: String,
        source: APIKeySource
    ) -> Result<ProviderConnectionProbeResult, Error> {
        let credential: WebSessionCredential? = switch source {
        case .oauthToken:
            keychain.readOAuthToken(forProvider: providerKey).map { .oauthToken($0) }
        case .sessionKey:
            keychain.readSessionKey(forProvider: providerKey).map { .sessionKey($0) }
                ?? ProviderCredentialRegistry.resolveLocalWebSessionCredential(
                    for: providerKey,
                    cursorStateDBURL: cursorStateDBURL
                )
        default:
            ProviderCredentialRegistry.resolveWebSessionCredential(
                for: providerKey,
                keychain: keychain,
                cursorStateDBURL: cursorStateDBURL
            )
        }
        guard let credential else {
            return .failure(ProviderConnectionTestError.missingCredential)
        }
        do {
            let activeCredential = try WebSessionQuotaPoller.refreshOAuthCredentialIfNeeded(
                for: providerKey,
                credential: credential,
                keychain: keychain,
                runner: directAPIResponseRunner
            )
            return ProviderConnectionProbe.probeWebSession(
                providerKey: providerKey,
                credential: activeCredential,
                runner: directAPIResponseRunner
            )
        } catch {
            return .failure(ProviderConnectionProbe.mapToConnectionError(error))
        }
    }
}
