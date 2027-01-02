import Foundation
import ZMeterCore

extension Store {
    var autoRefreshConstraintReason: AutoRefreshConstraintReason? {
        get { quotaStore.autoRefreshConstraintReason }
        set { quotaStore.autoRefreshConstraintReason = newValue }
    }

    var isAutoRefreshConstraintBannerDismissed: Bool {
        get { quotaStore.isAutoRefreshConstraintBannerDismissed }
        set { quotaStore.isAutoRefreshConstraintBannerDismissed = newValue }
    }

    var showsAutoRefreshConstraintBanner: Bool {
        autoRefreshConstraintReason != nil && !isAutoRefreshConstraintBannerDismissed
    }

    func syncAutoRefreshConstraintReason() {
        let next = AutoRefreshConstraintReason.resolve(
            refreshInterval: quotaSettings.refreshInterval,
            isLowPowerModeEnabled: isLowPowerModeEnabled(),
            thermalState: thermalStateProvider()
        )
        if autoRefreshConstraintReason != next {
            autoRefreshConstraintReason = next
            if next == nil {
                isAutoRefreshConstraintBannerDismissed = false
            }
        }
    }

    func dismissAutoRefreshConstraintBanner() {
        isAutoRefreshConstraintBannerDismissed = true
    }
}
