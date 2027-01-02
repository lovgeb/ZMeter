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

    /// Last manual exchange-rate refresh failure, surfaced inline in Preferred Currency settings.
    var exchangeRateRefreshError: ExchangeRateRefreshFailure? {
        get { usageStore.exchangeRateRefreshError }
        set { usageStore.exchangeRateRefreshError = newValue }
    }

    func setPreferredCurrency(_ currency: PreferredCurrency) {
        var next = quotaSettings
        next.setPreferredCurrency(currency)
        applyQuotaSettings(next)
        if exchangeRateRefreshError != nil {
            exchangeRateRefreshError = nil
        }
        periodSubscriptionSummaryCache.invalidate()
        onUpdate?()
    }

    func dismissExchangeRateRefreshError() {
        exchangeRateRefreshError = nil
    }

    /// Refreshes daily USD-base FX rates off the main actor when stale or forced.
    /// Never blocks popover rendering; keeps the last cached table or bundled fallback on failure.
    func maybeRefreshExchangeRates(force: Bool = false) {
        guard !isRefreshingExchangeRates else { return }
        let currentNow = now()
        if !force, !exchangeRates.isStale(now: currentNow) || exchangeRateStore.isInFailureBackoff(now: currentNow) {
            return
        }
        if force {
            exchangeRateRefreshError = nil
        }
        isRefreshingExchangeRates = true
        let rateStore = exchangeRateStore
        exchangeRateTask?.cancel()
        exchangeRateTask = Task { [weak self] in
            let result = await rateStore.refreshIfNeeded(force: force, now: currentNow)
            guard !Task.isCancelled else { return }
            self?.applyRefreshedExchangeRates(result, surfaceFailure: force)
        }
    }

    func applyRefreshedExchangeRates(_ updated: ExchangeRateTable) {
        applyRefreshedExchangeRates(ExchangeRateRefreshResult(table: updated), surfaceFailure: false)
    }

    func applyRefreshedExchangeRates(
        _ result: ExchangeRateRefreshResult,
        surfaceFailure: Bool = false
    ) {
        isRefreshingExchangeRates = false
        if let failure = result.failure {
            if surfaceFailure {
                exchangeRateRefreshError = failure
            }
        } else if exchangeRateRefreshError != nil {
            exchangeRateRefreshError = nil
        }
        if result.table != exchangeRates {
            exchangeRates = result.table
            periodSubscriptionSummaryCache.invalidate()
            _ = syncStatusBarState()
            syncWidgetSnapshot()
            onUpdate?()
        }
    }
}
