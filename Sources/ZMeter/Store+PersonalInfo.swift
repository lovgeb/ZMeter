import Foundation
import ZMeterCore

extension Store {
    func setHidePersonalInfo(_ hidden: Bool) {
        let changed = quotaSettings.hidePersonalInfo != hidden
        var next = quotaSettings
        next.setHidePersonalInfo(hidden)
        applyQuotaSettings(next)
        if changed {
            syncWidgetSnapshot(immediateReload: true)
        }
    }

    func toggleHidePersonalInfo() {
        setHidePersonalInfo(!quotaSettings.hidePersonalInfo)
    }
}
