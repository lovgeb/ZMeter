import Foundation

extension WebSessionQuotaPoller {
    struct PollTarget: Sendable {
        let provider: String
        let credential: WebSessionCredential
    }

    static func resolvePollTargets(
        keychain: APIKeyStoring,
        pausedProviderKeys: Set<String>,
        cursorStateDBURL: URL? = nil
    ) -> [(provider: String, credential: WebSessionCredential)] {
        resolvePollEntries(
            keychain: keychain,
            pausedProviderKeys: pausedProviderKeys,
            cursorStateDBURL: cursorStateDBURL,
            backoff: QuotaBackoffContext()
        ).compactMap { entry in
            if case let .poll(target) = entry {
                return (provider: target.provider, credential: target.credential)
            }
            return nil
        }
    }

    static func resolvePollEntries(
        keychain: APIKeyStoring,
        pausedProviderKeys: Set<String>,
        cursorStateDBURL: URL? = nil,
        backoff: QuotaBackoffContext = QuotaBackoffContext()
    ) -> [QuotaPollingSupport.ResolvedPollTarget<PollTarget>] {
        let backgroundKeychain = keychain.nonInteractive
        let normalizedPaused = Set(pausedProviderKeys.map(ProviderCatalog.normalizeProviderKey))
        var entries: [QuotaPollingSupport.ResolvedPollTarget<PollTarget>] = []

        for providerKey in supportedProviderKeys {
            guard !normalizedPaused.contains(providerKey) else { continue }
            if !backoff.ignore,
               let remaining = backoff.store?.remainingBackoff(
                   for: .webSession(provider: providerKey),
                   at: backoff.now
               )
            {
                entries.append(.rateLimited(provider: providerKey, retryAfter: remaining))
                continue
            }
            if let credential = ProviderCredentialRegistry.resolveWebSessionCredential(
                for: providerKey,
                keychain: backgroundKeychain,
                cursorStateDBURL: cursorStateDBURL
            ) {
                entries.append(.poll(PollTarget(provider: providerKey, credential: credential)))
            }
        }
        return entries
    }
}
