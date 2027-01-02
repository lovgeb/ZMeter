import Carbon.HIToolbox
import Foundation
import ZMeterCore

extension Store {
    @discardableResult
    func setCycleProviderHotkey(_ hotkey: GlobalHotkey?) -> Bool {
        commitHotkey(hotkey, for: .cycleProvider)
    }

    static func providerCyclingUndoMessage(
        from previousMode: StatusBarQuotaSourceMode,
        chinese: Bool = prefersChinese
    ) -> String {
        switch previousMode {
        case .autoLimiting:
            L("Switched from Auto: Limiting to Pinned", chinese: chinese)
        case .frontmostApp:
            L("Switched from Frontmost App to Pinned", chinese: chinese)
        case .pinned:
            L("Provider order updated", chinese: chinese)
        }
    }

    @discardableResult
    func cyclePrimaryTrackedProvider(step: Int = 1) -> Bool {
        let message = Self.providerCyclingUndoMessage(from: quotaSettings.statusBarSourceMode)
        return performProviderOrderMutation(undoMessage: message) { next in
            next.cyclePrimaryTrackedProvider(
                step: step,
                detected: quotas,
                context: quotaDefaultContext
            )
        }
    }

    @discardableResult
    func selectTrackedProvider(at index: Int) -> Bool {
        let message = Self.providerCyclingUndoMessage(from: quotaSettings.statusBarSourceMode)
        return performProviderOrderMutation(undoMessage: message) { next in
            next.selectTrackedProvider(
                at: index,
                detected: quotas,
                context: quotaDefaultContext
            )
        }
    }

    func requestSettingsSearchFocus() {
        settingsSearchFocusRequestID &+= 1
    }

    func clearSettingsSearch() {
        settingsSearchQuery = ""
    }
}
