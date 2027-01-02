import SwiftUI
import ZMeterCore

extension SpendBudgetSettingsSection {
    static func agentCapPlaceholder(currencyContext: CurrencyDisplayContext = .usdFallback) -> String {
        let currency = currencyContext.currency
        let converted = currencyContext.exchangeRates.convertFromUSD(50, to: currency)
        if currency.usesZeroDecimals {
            let rounded = max(100, (converted / 100).rounded() * 100)
            return String(format: "%.0f", rounded)
        }
        return "50"
    }

    static func validationMessage(
        for currency: SubscriptionCurrency,
        chinese: Bool = prefersChinese
    ) -> String {
        if currency == .usd {
            return L("Enter a positive USD amount (e.g. 100) or leave blank to clear.", chinese: chinese)
        }
        let sample = SpendBudgetFormatter.sampleCapAmount(for: currency)
        if chinese {
            return "请输入正数 \(currency.isoCode) 金额（例如 \(sample)），或留空清除。"
        }
        return "Enter a positive \(currency.isoCode) amount (e.g. \(sample)) or leave blank to clear."
    }

    static func formatEditableCap(
        _ value: Double?,
        currencyContext: CurrencyDisplayContext = .usdFallback
    ) -> String {
        guard let sanitizedUSD = SpendBudgetSanitizer.sanitizeCapUSD(value) else { return "" }
        let currency = currencyContext.currency
        let displayValue = currencyContext.exchangeRates.convertFromUSD(sanitizedUSD, to: currency)
        if currency.usesZeroDecimals {
            return String(format: "%.0f", displayValue.rounded())
        }
        let whole = displayValue.rounded()
        if abs(displayValue - whole) < 0.005 {
            return String(format: "%.0f", whole)
        }
        return String(format: "%.2f", displayValue)
    }

    static func applyCap(
        input: inout String,
        validationError: inout String?,
        currencyContext: CurrencyDisplayContext = .usdFallback,
        setCap: (Double?) -> Void
    ) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            clearCap(input: &input, validationError: &validationError, setCap: setCap)
            return
        }
        guard let parsedUSD = SpendBudgetSanitizer.parseCap(trimmed, currencyContext: currencyContext) else {
            validationError = validationMessage(for: currencyContext.currency)
            return
        }
        validationError = nil
        setCap(parsedUSD)
        input = formatEditableCap(parsedUSD, currencyContext: currencyContext)
    }

    static func clearCap(
        input: inout String,
        validationError: inout String?,
        setCap: (Double?) -> Void
    ) {
        validationError = nil
        setCap(nil)
        input = ""
    }

    static func shouldShowNotificationPermissionWarning(
        notificationsEnabled: Bool,
        authStatus: SpendBudgetNotificationAuthStatus
    ) -> Bool {
        notificationsEnabled && authStatus == .denied
    }
}

/// Non-blocking amber inline recovery notice surfaced in `SpendBudgetSettingsSection`
/// when budget notifications are enabled but blocked in macOS System Settings.
struct BudgetNotificationRecoveryNoticeView: View {
    let statusColors: StatusColorPreferences
    let onOpenSettings: () -> Void

    var body: some View {
        let message = L(
            "Notifications are blocked by macOS. Spend alerts will only appear in the popover until allowed."
        )
        let buttonTitle = L("Open Notification Settings")

        SettingsInlineNoticeStrip(
            tone: .warning,
            iconName: "exclamationmark.triangle",
            title: message,
            layout: .stacked,
            statusColors: statusColors
        ) { warningColor in
            Spacer(minLength: 0)
            SettingsNoticeCapsuleButton(
                title: buttonTitle,
                tint: warningColor,
                action: onOpenSettings
            )
            .accessibilityLabel(buttonTitle)
            .accessibilityHint(L("Opens macOS Notification Settings to allow alerts for ZMeter."))
        }
    }
}
