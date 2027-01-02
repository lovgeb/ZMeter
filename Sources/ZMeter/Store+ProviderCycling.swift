import Carbon.HIToolbox
import Foundation
import ZMeterCore

extension Store {
    @discardableResult
    func setCycleProviderHotkey(_ hotkey: GlobalHotkey?) -> Bool {
        commitHotkey(hotkey, for: .cycleProvider)
    }

    @discardableResult
    func cyclePrimaryTrackedProvider(step: Int = 1) -> Bool {
        var next = quotaSettings
        let changed = next.cyclePrimaryTrackedProvider(
            step: step,
            detected: quotas,
            context: quotaDefaultContext
        )
        guard changed else { return false }
        applyQuotaSettings(next)
        return true
    }

    @discardableResult
    func selectTrackedProvider(at index: Int) -> Bool {
        var next = quotaSettings
        let changed = next.selectTrackedProvider(
            at: index,
            detected: quotas,
            context: quotaDefaultContext
        )
        guard changed else { return false }
        applyQuotaSettings(next)
        return true
    }

    func requestSettingsSearchFocus() {
        settingsSearchFocusRequestID &+= 1
    }

    func clearSettingsSearch() {
        settingsSearchQuery = ""
    }
}
