import Foundation

extension DirectAPIBalancePoller {
    struct TargetResolutionOptions {
        let pausedProviderKeys: Set<String>
        let customProviders: [CustomProviderEntry]
        let kiroDatabaseURL: URL?
        let ghAuthTokenProvider: (() -> String?)?
        let ampSecretsURL: URL?
        let backoff: QuotaBackoffContext

        init(
            pausedProviderKeys: Set<String>,
            customProviders: [CustomProviderEntry],
            kiroDatabaseURL: URL? = nil,
            ghAuthTokenProvider: (() -> String?)?,
            ampSecretsURL: URL? = nil,
            backoff: QuotaBackoffContext
        ) {
            self.pausedProviderKeys = pausedProviderKeys
            self.customProviders = customProviders
            self.kiroDatabaseURL = kiroDatabaseURL
            self.ghAuthTokenProvider = ghAuthTokenProvider
            self.ampSecretsURL = ampSecretsURL
            self.backoff = backoff
        }
    }

    static func resolvePollTargets(
        keychain: APIKeyStoring,
        environment: [String: String],
        localConfigURL: URL,
        ampSecretsURL: URL? = nil,
        pausedProviderKeys: Set<String>,
        customProviders: [CustomProviderEntry] = [],
        kiroDatabaseURL: URL? = nil,
        ghAuthTokenProvider: (() -> String?)? = nil
    ) -> [PollTarget] {
        let options = TargetResolutionOptions(
            pausedProviderKeys: pausedProviderKeys,
            customProviders: customProviders,
            kiroDatabaseURL: kiroDatabaseURL,
            ghAuthTokenProvider: ghAuthTokenProvider,
            ampSecretsURL: ampSecretsURL,
            backoff: QuotaBackoffContext()
        )
        return resolvePollEntries(
            keychain: keychain,
            environment: environment,
            localConfigURL: localConfigURL,
            options: options
        ).compactMap { entry in
            if case let .poll(target) = entry { return target }
            return nil
        }
    }

    static func resolvePollEntries(
        keychain: APIKeyStoring,
        environment: [String: String],
        localConfigURL: URL,
        options: TargetResolutionOptions
    ) -> [QuotaPollingSupport.ResolvedPollTarget<PollTarget>] {
        let backgroundKeychain = keychain.nonInteractive
        let normalizedPaused = Set(options.pausedProviderKeys.map(ProviderCatalog.normalizeProviderKey))
        var entries: [QuotaPollingSupport.ResolvedPollTarget<PollTarget>] = []
        var seenProviders = Set<String>()

        for providerKey in supportedProviderKeys {
            guard !normalizedPaused.contains(providerKey) else { continue }
            if !options.backoff.ignore,
               let remaining = options.backoff.store?.remainingBackoff(
                   for: .directAPI(provider: providerKey),
                   at: options.backoff.now
               )
            {
                seenProviders.insert(providerKey)
                entries.append(.rateLimited(provider: providerKey, retryAfter: remaining))
                continue
            }
            let resolved = ProviderCredentialRegistry.resolveCredential(
                for: providerKey,
                keychain: backgroundKeychain,
                environment: environment,
                localConfigURL: localConfigURL,
                kiroDatabaseURL: options.kiroDatabaseURL,
                ghAuthTokenProvider: options.ghAuthTokenProvider,
                ampSecretsURL: options.ampSecretsURL
            )
            if let key = resolved.key, !key.isEmpty {
                seenProviders.insert(providerKey)
                entries.append(.poll(PollTarget(provider: providerKey, apiKey: key, customEntry: nil)))
            }
        }

        entries.append(contentsOf: resolveCustomPollEntries(
            customProviders: options.customProviders,
            backgroundKeychain: backgroundKeychain,
            normalizedPaused: normalizedPaused,
            seenProviders: &seenProviders,
            backoff: options.backoff
        ))
        return entries
    }

    private static func resolveCustomPollEntries(
        customProviders: [CustomProviderEntry],
        backgroundKeychain: APIKeyStoring,
        normalizedPaused: Set<String>,
        seenProviders: inout Set<String>,
        backoff: QuotaBackoffContext
    ) -> [QuotaPollingSupport.ResolvedPollTarget<PollTarget>] {
        var entries: [QuotaPollingSupport.ResolvedPollTarget<PollTarget>] = []
        for rawEntry in customProviders {
            guard let entry = rawEntry.sanitized,
                  !ProviderCatalog.isReservedProviderKey(entry.key),
                  entry.hasConfiguredEndpoint,
                  !normalizedPaused.contains(entry.key),
                  !seenProviders.contains(entry.key) else { continue }
            if !backoff.ignore,
               let remaining = backoff.store?.remainingBackoff(
                   for: .directAPI(provider: entry.key),
                   at: backoff.now
               )
            {
                seenProviders.insert(entry.key)
                entries.append(.rateLimited(provider: entry.key, retryAfter: remaining))
                continue
            }
            let account = KeychainStore.providerAccount(for: entry.key)
            if let rawKey = backgroundKeychain.readKey(account: account) {
                let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
                if !key.isEmpty {
                    ZMeterLogger.registerSensitiveValue(key, forKey: account)
                    seenProviders.insert(entry.key)
                    entries.append(.poll(PollTarget(provider: entry.key, apiKey: key, customEntry: entry)))
                }
            }
        }
        return entries
    }
}
