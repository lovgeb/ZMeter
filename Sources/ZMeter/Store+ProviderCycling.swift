import Carbon.HIToolbox
import Foundation
import ZMeterCore

extension Store {
    @discardableResult
    func setCycleProviderHotkey(_ hotkey: GlobalHotkey?) -> Bool {
        let sanitized: GlobalHotkey?
        if let hotkey {
            guard let valid = hotkey.sanitized else {
                return false
            }
            sanitized = valid
        } else {
            sanitized = nil
        }

        if let sanitized, sanitized == quotaSettings.globalHotkey {
            onGlobalHotkeyCaptureChange?(false)
            cycleProviderHotkeyState = .conflict(
                rejected: sanitized,
                retained: quotaSettings.cycleProviderHotkey,
                status: GlobalHotkeyManager.conflictStatus
            )
            return false
        }

        if let onCycleProviderHotkeyCommit {
            guard onCycleProviderHotkeyCommit(sanitized) else {
                return false
            }
        }

        var next = quotaSettings
        next.setCycleProviderHotkey(sanitized)
        applyQuotaSettings(next)
        onCycleProviderHotkeyChange?(quotaSettings.cycleProviderHotkey)
        return true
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
