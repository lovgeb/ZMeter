import Foundation
import ZMeterCore

extension Store {
    @discardableResult
    func toggleQuotaAlertThreshold(_ percent: Int) -> Bool {
        var next = quotaSettings
        let changed = next.toggleAlertThreshold(percent)
        guard changed else { return false }
        applyQuotaSettings(next)
        return true
    }

    @discardableResult
    func addQuotaAlertThreshold(_ percent: Int) -> Bool {
        var next = quotaSettings
        let added = next.addAlertThreshold(percent)
        guard added else { return false }
        applyQuotaSettings(next)
        return true
    }

    func removeQuotaAlertThreshold(_ percent: Int) {
        var next = quotaSettings
        next.removeAlertThreshold(percent)
        guard next != quotaSettings else { return }
        applyQuotaSettings(next)
    }

    func setQuotaPaceAlertsEnabled(_ enabled: Bool) {
        var next = quotaSettings
        next.setPaceAlertsEnabled(enabled)
        applyQuotaSettings(next)
    }
}
