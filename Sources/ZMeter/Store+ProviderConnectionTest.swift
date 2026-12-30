import Foundation
import ZMeterCore

extension Store {
    func testProviderConnection(
        forProvider rawProviderKey: String,
        overrideAPIKey: String? = nil
    ) {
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
        runProviderConnectionProbe(context: context, fromSave: false, overrideAPIKey: overrideAPIKey)
    }

    func runProviderConnectionProbe(
        context: APIKeyTestContext,
        fromSave: Bool,
        overrideAPIKey: String? = nil
    ) {
        let isDraftProbe = overrideAPIKey != nil
        service.testProviderConnection(
            forProvider: context.targetKey,
            overrideAPIKey: overrideAPIKey
        ) { [weak self] result in
            DispatchQueue.main.async {
                self?.handleProviderConnectionTestResult(
                    result,
                    context: context,
                    fromSave: fromSave,
                    isDraftProbe: isDraftProbe
                )
            }
        }
    }

    private func handleProviderConnectionTestResult(
        _ result: Result<ProviderConnectionProbeResult, Error>,
        context: APIKeyTestContext,
        fromSave: Bool,
        isDraftProbe: Bool
    ) {
        guard context.revision == apiKeyStateRevision else { return }
        isTestingAPIKey = false
        if testingKeyTargetID == context.targetID {
            testingKeyTargetID = nil
        }

        let notice: QuotaStatusNotice
        switch result {
        case let .success(probe):
            if isDraftProbe {
                notice = draftStatusNotice(for: probe, targetKey: context.targetKey)
            } else {
                let keyState = APIKeyState(source: probe.source, hasKeychainKey: probe.source == .keychain)
                providerKeySources[context.targetKey] = probe.source
                providerKeychainPresence[context.targetKey] = keyState.hasKeychainKey
                if context.targetKey == "z.ai" {
                    applyAPIKeyState(keyState)
                }
                mergeProbedQuotas(probe.quotas)
                notice = statusNotice(for: probe, targetKey: context.targetKey, fromSave: fromSave)
            }
        case let .failure(error):
            if !isDraftProbe, (error as? ProviderConnectionTestError) == .missingCredential {
                providerKeySources[context.targetKey] = .none
                providerKeychainPresence[context.targetKey] = false
                if context.targetKey == "z.ai" {
                    applyAPIKeyState(APIKeyState(source: .none, hasKeychainKey: false))
                }
            }
            notice = QuotaStatusNotice(
                kind: .error,
                message: ZMeterLogger.redact(
                    Self.conciseProviderConnectionErrorMessage(
                        from: error,
                        apiKeySource: keySource(forProvider: context.targetKey)
                    )
                )
            )
        }

        providerStatusNotices[context.targetKey] = notice
        if context.targetKey == "z.ai" {
            quotaStatusNotice = notice
        }
        if !isDraftProbe {
            persistSnapshotCache()
            syncWidgetSnapshot(immediateReload: true)
        }
        onUpdate?()
    }

    private func draftStatusNotice(
        for probe: ProviderConnectionProbeResult,
        targetKey: String
    ) -> QuotaStatusNotice {
        switch probe.status {
        case .connectedWithQuota:
            return QuotaStatusNotice(
                kind: .success,
                message: L("Draft verified — click Save & Test to store in Keychain")
            )
        case .connectedWithoutQuota:
            if ProviderCredentialRegistry.descriptor(for: targetKey) != nil {
                let providerName = providerDisplayName(for: targetKey)
                return QuotaStatusNotice(
                    kind: .warning,
                    message: String(
                        format: L("Draft tested — no %@ quota returned yet. Click Save & Test to store in Keychain"),
                        providerName
                    )
                )
            }
            return QuotaStatusNotice(
                kind: .success,
                message: L("Draft verified — click Save & Test to store in Keychain")
            )
        case .credentialVerifiedNoEndpoint:
            return QuotaStatusNotice(
                kind: .warning,
                message: L("Credential found — no test endpoint for this provider")
            )
        }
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
                return L("No API key found for this provider", chinese: chinese)
            case .authenticationFailed:
                return L("Authentication failed — check your API key", chinese: chinese)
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
}
