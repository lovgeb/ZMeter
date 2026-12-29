import Foundation
import ZMeterCore

extension Store {
    func setDailySpendCapUSD(_ cap: Double?) {
        var next = quotaSettings
        next.setDailySpendCapUSD(cap)
        applyQuotaSettings(next)
    }

    func setMonthlySpendCapUSD(_ cap: Double?) {
        var next = quotaSettings
        next.setMonthlySpendCapUSD(cap)
        applyQuotaSettings(next)
    }

    func setAgentMonthlySpendCapUSD(_ cap: Double?, forAgent rawKey: String) {
        var next = quotaSettings
        next.setAgentMonthlySpendCapUSD(cap, forAgent: rawKey)
        applyQuotaSettings(next)
    }
}
