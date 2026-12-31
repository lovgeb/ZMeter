import Foundation
import ZMeterCore

extension Store {
    func setHidePersonalInfo(_ hidden: Bool) {
        var next = quotaSettings
        next.setHidePersonalInfo(hidden)
        applyQuotaSettings(next)
    }

    func toggleHidePersonalInfo() {
        setHidePersonalInfo(!quotaSettings.hidePersonalInfo)
    }
}
