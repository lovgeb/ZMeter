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
        var next = quotaSettings
        next.setDisableKeychainAccess(disabled)
        applyQuotaSettings(next)
    }

    static func applyInitialGlobalPreferences(_ settings: QuotaDisplaySettings) {
        AppLanguage.setUserPreference(settings.appLanguage)
        KeychainAccessPolicy.setUserPreferenceDisabled(settings.disableKeychainAccess)
        NetworkProxyConfiguration.setActiveProxyURL(settings.networkProxyURL)
    }

    func refreshAllKeychainBackedStates() {
        refreshAPIKeyState()
        refreshAllProviderKeyStates()
        refreshAccountProfileKeyStates()
    }
}
