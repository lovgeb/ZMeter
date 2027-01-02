import Foundation
import ZMeterCore

extension Store {
    var claudeOrganizations: [ClaudeOrganization] {
        get { settingsStore.claudeOrganizations }
        set { settingsStore.claudeOrganizations = newValue }
    }

    var isLoadingClaudeOrganizations: Bool {
        get { settingsStore.isLoadingClaudeOrganizations }
        set { settingsStore.isLoadingClaudeOrganizations = newValue }
    }

    var claudeOAuthOrganizationID: String? {
        get { settingsStore.claudeOAuthOrganizationID }
        set { settingsStore.claudeOAuthOrganizationID = newValue }
    }

    var resolvedClaudeOrganizationID: String? {
        let saved = QuotaDisplaySettings.sanitizeClaudeOrganizationID(quotaSettings.claudeOrganizationID)
        if let selected = WebSessionQuotaPoller.selectOrganization(from: claudeOrganizations, preferredID: saved) {
            return selected.id
        }
        return saved
    }

    func loadClaudeOrganizations(forceRefresh: Bool = false) {
        guard hasSessionKeyInKeychain(forProvider: "claude"), !isKeychainAccessDisabled else {
            claudeOrganizations = []
            isLoadingClaudeOrganizations = false
            return
        }
        let revision = apiKeyStateRevision
        isLoadingClaudeOrganizations = true
        service.discoverClaudeOrganizations(forceRefresh: forceRefresh) { [weak self] result in
            DispatchQueue.main.async {
                guard let self, revision == self.apiKeyStateRevision else { return }
                self.isLoadingClaudeOrganizations = false
                guard self.hasSessionKeyInKeychain(forProvider: "claude") else {
                    self.claudeOrganizations = []
                    return
                }
                self.handleDiscoveredClaudeOrganizations(result, forceRefresh: forceRefresh)
            }
        }
    }

    func selectClaudeOrganization(_ rawOrganizationID: String) {
        let trimmed = rawOrganizationID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if quotaSettings.claudeOrganizationID == trimmed { return }
        var next = quotaSettings
        next.setClaudeOrganizationID(trimmed)
        applyQuotaSettings(next)
        quotas.removeAll { ProviderCatalog.normalizeProviderKey($0.canonicalKey) == "claude" }
        lastQuotaFetch = nil
        service.invalidateClaudeWebSessionBackoff()
        maybeFetchQuota(force: true, immediateWidgetReload: true, ignoreBackoff: true)
    }

    func refreshClaudeOAuthOrganizationID() {
        guard hasOAuthTokenInKeychain(forProvider: "claude"), !isKeychainAccessDisabled else {
            claudeOAuthOrganizationID = nil
            return
        }
        let revision = apiKeyStateRevision
        service.loadClaudeOAuthOrganizationID { [weak self] orgID in
            DispatchQueue.main.async {
                guard let self, revision == self.apiKeyStateRevision else { return }
                self.claudeOAuthOrganizationID = self.hasOAuthTokenInKeychain(forProvider: "claude") ? orgID : nil
            }
        }
    }

    func clearClaudeOrganizationState(clearSavedPreference: Bool) {
        claudeOrganizations = []
        isLoadingClaudeOrganizations = false
        WebSessionQuotaPoller.clearOrganizationCache()
        if clearSavedPreference, quotaSettings.claudeOrganizationID != nil {
            var next = quotaSettings
            next.setClaudeOrganizationID(nil)
            applyQuotaSettings(next)
        }
    }

    func syncClaudeOrganizationsAfterProbe(_ probe: ProviderConnectionProbeResult, targetKey: String) {
        guard targetKey == "claude" else { return }
        if probe.source == .sessionKey {
            loadClaudeOrganizations(forceRefresh: false)
        } else if probe.source == .oauthToken {
            refreshClaudeOAuthOrganizationID()
        }
    }

    private func handleDiscoveredClaudeOrganizations(
        _ result: Result<[ClaudeOrganization], Error>,
        forceRefresh: Bool
    ) {
        switch result {
        case let .success(organizations):
            claudeOrganizations = organizations
            let savedID = QuotaDisplaySettings.sanitizeClaudeOrganizationID(quotaSettings.claudeOrganizationID)
            if let savedID, !organizations.contains(where: { $0.id == savedID }),
               let fallback = WebSessionQuotaPoller.selectOrganization(from: organizations, preferredID: nil)
            {
                var next = quotaSettings
                next.setClaudeOrganizationID(fallback.id)
                applyQuotaSettings(next)
                providerStatusNotices["claude"] = QuotaStatusNotice(
                    kind: .warning,
                    message: String(format: L("Saved workspace unavailable — switched to %@"), fallback.displayName)
                )
            } else if savedID == nil, organizations.count == 1, let onlyOrg = organizations.first {
                var next = quotaSettings
                next.setClaudeOrganizationID(onlyOrg.id)
                applyQuotaSettings(next)
            }
            onUpdate?()
        case let .failure(error):
            if forceRefresh {
                providerStatusNotices["claude"] = QuotaStatusNotice(
                    kind: .error,
                    message: ZMeterLogger.redact(
                        Self.conciseProviderConnectionErrorMessage(from: error, apiKeySource: .sessionKey)
                    )
                )
                onUpdate?()
            }
        }
    }
}
