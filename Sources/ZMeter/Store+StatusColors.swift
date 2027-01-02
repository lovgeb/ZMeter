import Foundation
import ZMeterCore

extension Store {
    func setHighContrastStatusColors(_ enabled: Bool) {
        var next = quotaSettings
        next.setHighContrastStatusColors(enabled)
        applyQuotaSettings(next)
    }

    func setStatusColorOverride(_ hex: String?, for level: StatusColorLevel) {
        var next = quotaSettings
        next.setStatusColorOverride(hex, for: level)
        applyQuotaSettings(next)
    }

    func clearStatusColorOverride(for level: StatusColorLevel) {
        setStatusColorOverride(nil, for: level)
    }

    func resetStatusColorOverrides() {
        var next = quotaSettings
        next.resetStatusColorOverrides()
        applyQuotaSettings(next)
    }
}
