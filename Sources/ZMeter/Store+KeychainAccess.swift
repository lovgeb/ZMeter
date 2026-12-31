import Foundation
import ZMeterCore

extension Store {
    var hasKeychainEnvironmentOverride: Bool {
        KeychainAccessPolicy.hasEnvironmentOverride
    }

    var isKeychainAccessDisabled: Bool {
        KeychainAccessPolicy.hasEnvironmentOverride || quotaSettings.disableKeychainAccess
    }

    func setDisableKeychainAccess(_ disabled: Bool) {
        applyQuotaSettings(quotaSettings.setDisableKeychainAccess(disabled))
    }

    static func applyInitialGlobalPreferences(_ settings: QuotaDisplaySettings) {
        AppLanguage.setUserPreference(settings.appLanguage)
        KeychainAccessPolicy.setUserPreferenceDisabled(settings.disableKeychainAccess)
    }

    func refreshAllKeychainBackedStates() {
        refreshAPIKeyState()
        refreshAllProviderKeyStates()
        refreshAccountProfileKeyStates()
    }
}
