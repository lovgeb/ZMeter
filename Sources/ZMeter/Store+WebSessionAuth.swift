import AppKit
import Foundation
import ZMeterCore

extension Store {
    var hasUnsavedWebSessionDrafts: Bool {
        providerSessionKeyDrafts.values.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            || oauthCallbackURLDrafts.values.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    func authMode(forProvider rawProviderKey: String) -> ProviderAuthMode {
        let key = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        let supported = ProviderAuthMode.supportedModes(for: key)
        if let selected = providerAuthModes[key], supported.contains(selected) {
            return selected
        }
        return ProviderAuthMode.defaultMode(for: keySource(forProvider: key), providerKey: key)
    }

    func setAuthMode(_ mode: ProviderAuthMode, forProvider rawProviderKey: String) {
        let key = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        guard !key.isEmpty, ProviderAuthMode.supportedModes(for: key).contains(mode) else { return }
        if providerAuthModes[key] != mode {
            providerAuthModes[key] = mode
        }
    }

    func sessionKeyDraft(forProvider rawProviderKey: String) -> String {
        let key = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        return providerSessionKeyDrafts[key] ?? ""
    }

    func setSessionKeyDraft(_ value: String, forProvider rawProviderKey: String) {
        let key = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        guard !key.isEmpty else { return }
        if value.isEmpty {
            providerSessionKeyDrafts.removeValue(forKey: key)
        } else {
            providerSessionKeyDrafts[key] = value
        }
    }

    func clearSessionKeyDraft(forProvider rawProviderKey: String) {
        let key = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        providerSessionKeyDrafts.removeValue(forKey: key)
    }

    func oauthCallbackDraft(forProvider rawProviderKey: String) -> String {
        let key = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        return oauthCallbackURLDrafts[key] ?? ""
    }

    func setOAuthCallbackDraft(_ value: String, forProvider rawProviderKey: String) {
        let key = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        guard !key.isEmpty else { return }
        if value.isEmpty {
            oauthCallbackURLDrafts.removeValue(forKey: key)
        } else {
            oauthCallbackURLDrafts[key] = value
        }
    }

    func hasUnsavedSessionOrOAuthDraft(forProvider rawProviderKey: String) -> Bool {
        let key = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        let hasSession = !(providerSessionKeyDrafts[key]?
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let hasCallback = !(oauthCallbackURLDrafts[key]?
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        return hasSession || hasCallback
    }

    @discardableResult
    func saveAndTestSessionKey(_ rawValue: String, forProvider rawProviderKey: String) async -> Bool {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let targetKey = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        guard !targetKey.isEmpty, ProviderAuthMode.supportsSessionKey(for: targetKey) else { return false }

        let targetID = "provider-session:\(targetKey)"
        apiKeyStateRevision &+= 1
        let context = APIKeyTestContext(
            targetKey: targetKey,
            targetID: targetID,
            revision: apiKeyStateRevision,
            authMode: .sessionKey
        )
        quotaNoticeGeneration &+= 1
        testingKeyTargetID = targetID
        isTestingAPIKey = true
        providerStatusNotices.removeValue(forKey: targetKey)

        let (saved, state) = await withCheckedContinuation { continuation in
            service.saveSessionKeyToKeychain(trimmed, forProvider: targetKey) { saved, state in
                continuation.resume(returning: (saved, state))
            }
        }
        guard context.revision == apiKeyStateRevision else { return false }
        guard saved else {
            finishFailedKeychainSave(
                targetKey: targetKey,
                targetID: targetID,
                message: L("Failed to save session key to Keychain")
            )
            return false
        }

        providerKeySources[targetKey] = state.source
        providerKeychainPresence[targetKey] = state.hasKeychainKey
        updateWebCredentialPresence(for: targetKey, hasAPIKey: state.hasKeychainKey, hasSessionKey: true)
        providerAuthModes[targetKey] = .sessionKey
        if sessionKeyDraft(forProvider: targetKey).trimmingCharacters(in: .whitespacesAndNewlines) == trimmed {
            clearSessionKeyDraft(forProvider: targetKey)
        }
        quotaNoticeGeneration &+= 1
        runProviderConnectionProbe(context: context, fromSave: true)
        return true
    }

    func clearSavedSessionKey(forProvider rawProviderKey: String) {
        let targetKey = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        guard !targetKey.isEmpty else { return }
        clearSessionKeyDraft(forProvider: targetKey)
        providerStatusNotices.removeValue(forKey: targetKey)
        if targetKey == "claude" {
            clearClaudeOrganizationState(clearSavedPreference: true)
        }
        clearKeychainCredential(
            delete: { completion in
                service.deleteSessionKeyFromKeychain(forProvider: targetKey) { _, state in
                    completion(state)
                }
            },
            applyClearedState: { store, state in
                store.providerKeySources[targetKey] = state.source
                store.providerKeychainPresence[targetKey] = state.hasKeychainKey
                store.updateWebCredentialPresence(for: targetKey, hasAPIKey: state.hasKeychainKey, hasSessionKey: false)
            }
        )
    }

    func startBrowserOAuthSignIn(forProvider rawProviderKey: String) {
        let targetKey = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        guard let config = BrowserOAuthProviderConfig.config(for: targetKey) else {
            providerStatusNotices[targetKey] = QuotaStatusNotice(
                kind: .error,
                message: L("Browser OAuth is not supported for this provider")
            )
            return
        }

        cancelBrowserOAuthSignIn(forProvider: activeOAuthProviderKey ?? targetKey, clearNotice: false)
        providerAuthModes[targetKey] = .browserOAuth
        providerStatusNotices.removeValue(forKey: targetKey)
        activeOAuthProviderKey = targetKey
        activeOAuthPort = nil
        activeOAuthAuthorizeURL = nil
        activeOAuthBrowserLaunchFailed = false
        oauthCallbackURLDrafts.removeValue(forKey: targetKey)

        let state = BrowserOAuthPKCE.generateRandomURLSafeString(byteCount: 24)
        let listener = OAuthLoopbackListener(
            expectedPath: config.callbackPath,
            expectedState: state,
            onReady: { [weak self] port in
                DispatchQueue.main.async {
                    self?.handleOAuthListenerReady(port: port, config: config, state: state)
                }
            },
            onCallback: { [weak self] target in
                DispatchQueue.main.async {
                    self?.completeBrowserOAuthWithCallbackURL(target, forProvider: targetKey)
                }
            },
            onError: { [weak self] message in
                DispatchQueue.main.async {
                    self?.handleOAuthListenerError(message, forProvider: targetKey)
                }
            }
        )
        oauthLoopbackListener = listener
        listener.start()
    }

    func cancelBrowserOAuthSignIn(forProvider rawProviderKey: String, clearNotice: Bool = true) {
        let targetKey = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        oauthLoopbackListener?.stop()
        oauthLoopbackListener = nil
        if activeOAuthProviderKey == targetKey || targetKey.isEmpty {
            activeOAuthProviderKey = nil
            activeOAuthPort = nil
            activeOAuthAuthorizeURL = nil
            activeOAuthBrowserLaunchFailed = false
            activeOAuthSession = nil
            isExchangingOAuthToken = false
        }
        if clearNotice, !targetKey.isEmpty {
            providerStatusNotices.removeValue(forKey: targetKey)
        }
    }

    @discardableResult
    func reopenActiveOAuthAuthorizeURL(forProvider rawProviderKey: String) -> Bool {
        let targetKey = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        guard activeOAuthProviderKey == targetKey, let url = activeOAuthAuthorizeURL else {
            return false
        }
        let opened = browserURLOpener(url)
        activeOAuthBrowserLaunchFailed = !opened
        return opened
    }

    func completeBrowserOAuthWithCallbackURL(_ rawInput: String, forProvider rawProviderKey: String) {
        let targetKey = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        let activeSession = activeOAuthSession.flatMap { $0.providerKey == targetKey ? $0 : nil }
        guard let config = BrowserOAuthProviderConfig.config(for: targetKey), let session = activeSession else {
            providerStatusNotices[targetKey] = QuotaStatusNotice(
                kind: .error,
                message: L("Start Browser OAuth sign-in before pasting a callback URL")
            )
            return
        }
        guard !session.isExpired(at: now()) else {
            cancelBrowserOAuthSignIn(forProvider: targetKey, clearNotice: false)
            providerStatusNotices[targetKey] = QuotaStatusNotice(
                kind: .error,
                message: L("OAuth sign-in session expired — please start sign-in again")
            )
            return
        }

        switch BrowserOAuthCallbackParser.parse(rawInput: rawInput, expectedState: session.state) {
        case let .failure(error):
            providerStatusNotices[targetKey] = QuotaStatusNotice(kind: .error, message: error.redactedDescription)
        case let .success(callback):
            exchangeOAuthAuthorizationCode(callback.code, config: config, session: session)
        }
    }

    func clearSavedOAuthToken(forProvider rawProviderKey: String) {
        let targetKey = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        guard !targetKey.isEmpty else { return }
        cancelBrowserOAuthSignIn(forProvider: targetKey, clearNotice: true)
        oauthCallbackURLDrafts.removeValue(forKey: targetKey)
        if targetKey == "claude" {
            claudeOAuthOrganizationID = nil
        }
        clearKeychainCredential(
            delete: { completion in
                service.deleteOAuthTokenFromKeychain(forProvider: targetKey) { _, state in
                    completion(state)
                }
            },
            applyClearedState: { store, state in
                store.providerKeySources[targetKey] = state.source
                store.providerKeychainPresence[targetKey] = state.hasKeychainKey
                store.updateWebCredentialPresence(for: targetKey, hasAPIKey: state.hasKeychainKey, hasOAuthToken: false)
            }
        )
    }

    func handleOAuthListenerReady(port: Int, config: BrowserOAuthProviderConfig, state: String) {
        guard activeOAuthProviderKey == config.providerKey else { return }
        guard let session = BrowserOAuthPKCE.makeSession(
            config: config,
            loopbackPort: port,
            state: state,
            now: now()
        ) else {
            handleOAuthListenerError("Could not build OAuth authorization URL.", forProvider: config.providerKey)
            return
        }
        activeOAuthPort = port
        activeOAuthSession = session
        activeOAuthAuthorizeURL = session.authorizeURL
        let opened = browserURLOpener(session.authorizeURL)
        activeOAuthBrowserLaunchFailed = !opened
    }

    func handleOAuthListenerError(_ message: String, forProvider targetKey: String) {
        guard activeOAuthProviderKey == targetKey else { return }
        oauthLoopbackListener?.stop()
        oauthLoopbackListener = nil
        activeOAuthProviderKey = nil
        activeOAuthPort = nil
        activeOAuthAuthorizeURL = nil
        activeOAuthBrowserLaunchFailed = false
        activeOAuthSession = nil
        isExchangingOAuthToken = false
        providerStatusNotices[targetKey] = QuotaStatusNotice(
            kind: .error,
            message: ZMeterLogger.redact(message)
        )
    }

    private func exchangeOAuthAuthorizationCode(
        _ code: String,
        config: BrowserOAuthProviderConfig,
        session: BrowserOAuthSession
    ) {
        let targetKey = config.providerKey
        oauthLoopbackListener?.stop()
        oauthLoopbackListener = nil
        isExchangingOAuthToken = true
        apiKeyStateRevision &+= 1
        let targetID = "provider-oauth:\(targetKey)"
        let context = APIKeyTestContext(
            targetKey: targetKey,
            targetID: targetID,
            revision: apiKeyStateRevision,
            authMode: .browserOAuth
        )
        testingKeyTargetID = targetID
        isTestingAPIKey = true
        providerStatusNotices.removeValue(forKey: targetKey)

        service.exchangeBrowserOAuthCode(code, config: config, session: session) { [weak self] result in
            DispatchQueue.main.async {
                guard let self, context.revision == self.apiKeyStateRevision else { return }
                self.isExchangingOAuthToken = false
                self.activeOAuthProviderKey = nil
                self.activeOAuthPort = nil
                self.activeOAuthAuthorizeURL = nil
                self.activeOAuthBrowserLaunchFailed = false
                self.activeOAuthSession = nil
                self.oauthCallbackURLDrafts.removeValue(forKey: targetKey)

                switch result {
                case let .success(payload):
                    let hasAPIKey = self.hasKeychainKey(forProvider: targetKey)
                    self.providerKeySources[targetKey] = hasAPIKey ? .keychain : .oauthToken
                    self.updateWebCredentialPresence(for: targetKey, hasAPIKey: hasAPIKey, hasOAuthToken: true)
                    self.providerAuthModes[targetKey] = .browserOAuth
                    if targetKey == "claude" {
                        self.claudeOAuthOrganizationID = payload.organizationID
                    }
                    self.runProviderConnectionProbe(context: context, fromSave: true)
                case let .failure(error):
                    self.isTestingAPIKey = false
                    if self.testingKeyTargetID == targetID {
                        self.testingKeyTargetID = nil
                    }
                    let message = (error as? BrowserOAuthError)?.redactedDescription
                        ?? ZMeterLogger.redact(error.localizedDescription)
                    self.providerStatusNotices[targetKey] = QuotaStatusNotice(kind: .error, message: message)
                    self.onUpdate?()
                }
            }
        }
    }

    private func finishFailedKeychainSave(targetKey: String, targetID: String, message: String) {
        isTestingAPIKey = false
        if testingKeyTargetID == targetID {
            testingKeyTargetID = nil
        }
        quotaNoticeGeneration &+= 1
        providerStatusNotices[targetKey] = QuotaStatusNotice(kind: .error, message: message)
        onUpdate?()
    }
}
