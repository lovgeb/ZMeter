import Foundation
import ZMeterCore

@MainActor
extension Store {
    /// Active display currency resolved from `quotaSettings.preferredCurrency`.
    var activeDisplayCurrency: SubscriptionCurrency {
        quotaSettings.preferredCurrency.resolved()
    }

    /// Bundled display currency and active USD-base FX rate table for views and caches.
    var currencyDisplayContext: CurrencyDisplayContext {
        CurrencyDisplayContext(currency: activeDisplayCurrency, exchangeRates: exchangeRates)
    }

    func setPreferredCurrency(_ currency: PreferredCurrency) {
        var next = quotaSettings
        next.setPreferredCurrency(currency)
        applyQuotaSettings(next)
        periodSubscriptionSummaryCache.invalidate()
        onUpdate?()
    }

    /// Refreshes daily USD-base FX rates off the main actor when stale or forced.
    /// Never blocks popover rendering; keeps the last cached table or bundled fallback on failure.
    func maybeRefreshExchangeRates(force: Bool = false) {
        guard !isRefreshingExchangeRates else { return }
        let currentNow = now()
        if !force, !exchangeRates.isStale(now: currentNow) {
            return
        }
        isRefreshingExchangeRates = true
        let store = exchangeRateStore
        exchangeRateTask?.cancel()
        exchangeRateTask = Task { [weak self] in
            let updated = await store.refreshIfNeeded(force: force, now: currentNow)
            guard !Task.isCancelled else { return }
            self?.applyRefreshedExchangeRates(updated)
        }
    }

    func applyRefreshedExchangeRates(_ updated: ExchangeRateTable) {
        isRefreshingExchangeRates = false
        if updated != exchangeRates {
            exchangeRates = updated
            periodSubscriptionSummaryCache.invalidate()
            _ = syncStatusBarState()
            syncWidgetSnapshot()
            onUpdate?()
        }
    }
}
