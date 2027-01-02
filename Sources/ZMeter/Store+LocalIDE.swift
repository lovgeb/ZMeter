import Foundation
import ZMeterCore

extension Store {
    func isLocalIDEProvider(_ rawProviderKey: String) -> Bool {
        runtimeCapability(forProvider: rawProviderKey) == .localIDE
    }

    func localIDEQuotaStatus(forProvider rawProviderKey: String) -> LocalIDEQuotaMetadata? {
        service.readLocalIDEQuotaStatus(forProvider: rawProviderKey)
    }

    func isTestingLocalIDEProvider(_ rawProviderKey: String) -> Bool {
        let key = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        return isTestingAPIKey && testingKeyTargetID == "provider-test:\(key)"
    }

    func testLocalIDEQuotaRead(forProvider rawProviderKey: String) {
        testProviderConnection(forProvider: rawProviderKey)
    }
}
