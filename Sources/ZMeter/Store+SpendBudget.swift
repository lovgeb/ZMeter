import Foundation
import ZMeterCore

@MainActor
extension Store {
    var activeSpendBudgetBreaches: [SpendBudgetBreach] {
        guard let snapshot else { return [] }
        return SpendBudgetEvaluator.evaluateCurrentBreaches(
            in: snapshot,
            settings: quotaSettings,
            referenceDate: now()
        )
    }

    var visibleSpendBudgetBreaches: [SpendBudgetBreach] {
        activeSpendBudgetBreaches.filter { !dismissedSpendBudgetAlerts.contains($0.alertKey.identifier) }
    }

    var topVisibleSpendBudgetBreach: SpendBudgetBreach? {
        visibleSpendBudgetBreaches.first
    }

    func setDailySpendCapUSD(_ cap: Double?) {
        var next = quotaSettings
        next.setDailySpendCapUSD(cap)
        applyQuotaSettings(next)
        if next.dailySpendCapUSD != nil, spendBudgetNotificationsEnabled {
            requestSpendBudgetNotificationAuthorizationIfNeeded()
        }
    }

    func setMonthlySpendCapUSD(_ cap: Double?) {
        var next = quotaSettings
        next.setMonthlySpendCapUSD(cap)
        applyQuotaSettings(next)
        if next.monthlySpendCapUSD != nil, spendBudgetNotificationsEnabled {
            requestSpendBudgetNotificationAuthorizationIfNeeded()
        }
    }

    func setAgentMonthlySpendCapUSD(_ cap: Double?, forAgent rawKey: String) {
        var next = quotaSettings
        next.setAgentMonthlySpendCapUSD(cap, forAgent: rawKey)
        applyQuotaSettings(next)
        let key = SubscriptionAttribution.canonicalKey(for: rawKey)
        if !key.isEmpty, next.agentMonthlySpendCapsUSD[key] != nil, spendBudgetNotificationsEnabled {
            requestSpendBudgetNotificationAuthorizationIfNeeded()
        }
    }

    func dismissSpendBudgetBreach(_ breach: SpendBudgetBreach) {
        let key = breach.alertKey.identifier
        guard !dismissedSpendBudgetAlerts.contains(key) else { return }
        dismissedSpendBudgetAlerts.insert(key)
        SpendBudgetAlertCoordinator.saveDismissedBannerKeys(dismissedSpendBudgetAlerts, to: defaults)
    }

    func setSpendBudgetNotificationsEnabled(_ enabled: Bool) {
        guard spendBudgetNotificationsEnabled != enabled else { return }
        spendBudgetNotificationsEnabled = enabled
        SpendBudgetAlertCoordinator.saveNotificationsEnabled(enabled, to: defaults)
        if enabled {
            Task { @MainActor [weak self] in
                guard let self else { return }
                let authorized = await self.spendBudgetAlertCoordinator.requestAuthorizationIfNeeded()
                if authorized {
                    self.evaluateSpendBudgetAlerts()
                }
            }
        }
    }

    func requestSpendBudgetNotificationAuthorizationIfNeeded() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let authorized = await self.spendBudgetAlertCoordinator.requestAuthorizationIfNeeded()
            if authorized {
                self.evaluateSpendBudgetAlerts()
            }
        }
    }

    func evaluateSpendBudgetAlerts() {
        spendBudgetAlertCoordinator.evaluateAndNotify(
            snapshot: snapshot,
            settings: quotaSettings,
            currencyContext: currencyDisplayContext,
            notificationsEnabled: spendBudgetNotificationsEnabled
        )
    }
}
