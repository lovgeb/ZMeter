import Foundation
import ZMeterCore

extension Store {
    func testProviderConnection(forProvider rawProviderKey: String) {
        guard !isTestingAPIKey else { return }
        let targetKey = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        guard !targetKey.isEmpty else { return }

        let targetID = "provider-test:\(targetKey)"
        apiKeyStateRevision &+= 1
        let context = APIKeyTestContext(targetKey: targetKey, targetID: targetID, revision: apiKeyStateRevision)
        quotaNoticeGeneration &+= 1
        testingKeyTargetID = targetID
        isTestingAPIKey = true
        providerStatusNotices.removeValue(forKey: targetKey)
        if targetKey == "z.ai" {
            quotaStatusNotice = nil
        }
        runProviderConnectionProbe(context: context, fromSave: false)
    }

    func runProviderConnectionProbe(context: APIKeyTestContext, fromSave: Bool) {
        service.testProviderConnection(forProvider: context.targetKey) { [weak self] result in
            DispatchQueue.main.async {
                self?.handleProviderConnectionTestResult(result, context: context, fromSave: fromSave)
            }
        }
    }

    private func handleProviderConnectionTestResult(
        _ result: Result<ProviderConnectionProbeResult, Error>,
        context: APIKeyTestContext,
        fromSave: Bool
    ) {
        guard context.revision == apiKeyStateRevision else { return }
        isTestingAPIKey = false
        if testingKeyTargetID == context.targetID {
            testingKeyTargetID = nil
        }

        let notice: QuotaStatusNotice
        switch result {
        case let .success(probe):
            let keyState = APIKeyState(source: probe.source, hasKeychainKey: probe.source.isKeychainBacked)
            providerKeySources[context.targetKey] = probe.source
            providerKeychainPresence[context.targetKey] = keyState.hasKeychainKey
            if context.targetKey == "z.ai" {
                applyAPIKeyState(keyState)
            }
            mergeProbedQuotas(probe.quotas)
            notice = statusNotice(for: probe, targetKey: context.targetKey, fromSave: fromSave)
        case let .failure(error):
            if (error as? ProviderConnectionTestError) == .missingCredential {
                providerKeySources[context.targetKey] = .none
                providerKeychainPresence[context.targetKey] = false
                if context.targetKey == "z.ai" {
                    applyAPIKeyState(APIKeyState(source: .none, hasKeychainKey: false))
                }
            }
            notice = QuotaStatusNotice(
                kind: .error,
                message: Self.conciseProviderConnectionErrorMessage(
                    from: error,
                    apiKeySource: keySource(forProvider: context.targetKey)
                )
            )
        }

        providerStatusNotices[context.targetKey] = notice
        if context.targetKey == "z.ai" {
            quotaStatusNotice = notice
        }
        persistSnapshotCache()
        syncWidgetSnapshot(immediateReload: true)
        onUpdate?()
    }

    private func mergeProbedQuotas(_ matched: [ProviderQuota]) {
        guard !matched.isEmpty else { return }
        let pausedKeys = Set(accountProfiles.filter(\.isPaused).map(\.accountKey))
        let activeMatched = matched.filter { !pausedKeys.contains($0.accountKey) }
        guard !activeMatched.isEmpty else { return }
        let newKeys = Set(activeMatched.map(\.accountKey))
        let remaining = quotas.filter { !newKeys.contains($0.accountKey) }
        quotas = QuotaParser.merge(tokscale: activeMatched + remaining, omp: [])
        lastSuccessfulQuotaFetch = now()
    }

    private func statusNotice(
        for probe: ProviderConnectionProbeResult,
        targetKey: String,
        fromSave: Bool
    ) -> QuotaStatusNotice {
        switch probe.status {
        case .connectedWithQuota:
            return QuotaStatusNotice(kind: .success, message: L("Connected — live quota updated"))
        case .connectedWithoutQuota:
            if ProviderCredentialRegistry.descriptor(for: targetKey) != nil {
                if fromSave {
                    if targetKey == "z.ai" {
                        return QuotaStatusNotice(
                            kind: .warning,
                            message: L("Key saved — no Z.ai quota returned yet")
                        )
                    }
                    let providerName = providerDisplayName(for: targetKey)
                    return QuotaStatusNotice(
                        kind: .warning,
                        message: String(format: L("Key saved — no %@ quota returned yet"), providerName)
                    )
                }
                let providerName = providerDisplayName(for: targetKey)
                return QuotaStatusNotice(
                    kind: .warning,
                    message: String(format: L("No %@ quota returned yet"), providerName)
                )
            }
            return QuotaStatusNotice(kind: .success, message: L("Connected — credentials verified"))
        case .credentialVerifiedNoEndpoint:
            return QuotaStatusNotice(
                kind: .warning,
                message: L("Credential found — no test endpoint for this provider")
            )
        }
    }

    static func conciseProviderConnectionErrorMessage(
        from error: Error,
        apiKeySource: APIKeySource,
        chinese: Bool = prefersChinese
    ) -> String {
        if let probeError = error as? ProviderConnectionTestError {
            switch probeError {
            case .missingCredential:
                return missingCredentialMessage(for: apiKeySource, chinese: chinese)
            case .authenticationFailed:
                return authenticationFailedMessage(for: apiKeySource, chinese: chinese)
            case .timedOut:
                return L("Connection test timed out", chinese: chinese)
            case let .httpStatus(code):
                return String(format: L("Connection test failed (HTTP %d)", chinese: chinese), code)
            case .networkError:
                return L("Connection test failed — check network and try again", chinese: chinese)
            }
        }
        return conciseQuotaErrorMessage(from: error, apiKeySource: apiKeySource, chinese: chinese)
    }

    private static func missingCredentialMessage(for source: APIKeySource, chinese: Bool) -> String {
        switch source {
        case .sessionKey:
            L("No session key found for this provider", chinese: chinese)
        case .oauthToken:
            L("Not signed in — click Sign In to connect via Browser OAuth", chinese: chinese)
        default:
            L("No API key found for this provider", chinese: chinese)
        }
    }

    private static func authenticationFailedMessage(for source: APIKeySource, chinese: Bool) -> String {
        switch source {
        case .sessionKey:
            L("Session expired or invalid — paste a fresh session key", chinese: chinese)
        case .oauthToken:
            L("Browser OAuth session expired — sign in again", chinese: chinese)
        default:
            L("Authentication failed — check your API key", chinese: chinese)
        }
    }
}
