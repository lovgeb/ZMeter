import Foundation
import ZMeterCore

extension Store {
    /// Explicit user-initiated action that interactively reads Zed's macOS Keychain credential,
    /// stores it in ZMeter's own Keychain slot, and verifies the connection.
    func importZedCredentialFromKeychain() {
        guard !isTestingAPIKey else { return }
        guard !isKeychainAccessDisabled else {
            providerStatusNotices["zed"] = QuotaStatusNotice(
                kind: .error,
                message: L("Keychain access is disabled.")
            )
            return
        }

        let targetID = "provider-import:zed"
        apiKeyStateRevision &+= 1
        let revision = apiKeyStateRevision
        testingKeyTargetID = targetID
        isTestingAPIKey = true
        providerStatusNotices.removeValue(forKey: "zed")

        service.importZedCredentialFromKeychain { [weak self] result in
            DispatchQueue.main.async {
                guard let self, self.apiKeyStateRevision == revision else { return }
                self.isTestingAPIKey = false
                self.testingKeyTargetID = nil

                switch result {
                case let .success(state):
                    self.providerKeySources["zed"] = state.source
                    self.providerKeychainPresence["zed"] = state.hasKeychainKey
                    self.clearProviderKeyDraft(forProvider: "zed")
                    self.providerStatusNotices["zed"] = QuotaStatusNotice(
                        kind: .success,
                        message: L("Imported Zed credential from Keychain")
                    )
                    self.testProviderConnection(forProvider: "zed", authMode: .apiKey)
                case let .failure(error):
                    self.providerStatusNotices["zed"] = QuotaStatusNotice(
                        kind: .error,
                        message: error.localizedMessage()
                    )
                }
            }
        }
    }
}
