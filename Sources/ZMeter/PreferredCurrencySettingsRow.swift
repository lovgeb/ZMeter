import SwiftUI
import ZMeterCore

/// General settings row for selecting the preferred display currency (`Auto` or explicit ISO 4217)
/// alongside daily exchange-rate freshness metadata and a manual refresh button.
struct PreferredCurrencySettingsRow: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var usageStore: UsageStore
    @EnvironmentObject var quotaStore: QuotaStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let preferred = quotaStore.quotaSettings.preferredCurrency
        let autoResolved = PreferredCurrency.auto.resolved()
        let pillTitle = preferred.displayLabel()
        let freshness = usageStore.exchangeRates.freshnessLabel()

        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .center, spacing: 8) {
                Text(L("Preferred Currency"))
                    .font(ZType.rowTitle)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 6)
                NativeMenuPill(
                    items: currencyMenuItems(preferred: preferred, autoResolved: autoResolved),
                    animateHover: true,
                    accessibilityLabel: L("Preferred Currency"),
                    accessibilityValue: pillTitle
                ) { hovering in
                    HStack(spacing: 4) {
                        Text(pillTitle)
                            .font(ZType.microMedium.monospacedDigit())
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 7.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        Color.primary.opacity(
                            hovering
                                ? (colorScheme == .dark ? 0.14 : 0.10)
                                : (colorScheme == .dark ? 0.085 : 0.055)
                        ),
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(
                                Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10),
                                lineWidth: 0.5
                            )
                    }
                }
            }
            .hoverRowHighlight()

            HStack(alignment: .center, spacing: 6) {
                Text(freshness)
                    .font(ZType.micro)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Button {
                    performSettingsMicroAction(reduceMotion: reduceMotion) {
                        store.maybeRefreshExchangeRates(force: true)
                    }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(usageStore.isRefreshingExchangeRates ? Color.accentColor : Color.secondary)
                        .frame(width: 20, height: 20)
                        .background(
                            Color.primary.opacity(colorScheme == .dark ? 0.085 : 0.055),
                            in: Circle()
                        )
                        .overlay {
                            Circle()
                                .strokeBorder(
                                    Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10),
                                    lineWidth: 0.5
                                )
                        }
                }
                .buttonStyle(.plain)
                .disabled(usageStore.isRefreshingExchangeRates)
                .accessibleIconButton(L("Refresh exchange rates"))
            }

            if let failure = usageStore.exchangeRateRefreshError {
                exchangeRateFailureStrip(failure: failure)
            }
        }
    }

    private func exchangeRateFailureStrip(failure: ExchangeRateRefreshFailure) -> some View {
        let detail = failure.localizedMessage(
            usingFallback: usageStore.exchangeRates.source == .bundledFallback
        )
        return SettingsInlineNoticeStrip(
            tone: .critical,
            iconName: "exclamationmark.triangle.fill",
            title: L("Exchange rate refresh failed"),
            detail: detail,
            layout: .stacked,
            statusColors: quotaStore.quotaSettings.statusColors
        ) {
            SettingsNoticePillButton(
                title: L("Retry"),
                isDisabled: usageStore.isRefreshingExchangeRates
            ) {
                performSettingsMicroAction(reduceMotion: reduceMotion) {
                    store.maybeRefreshExchangeRates(force: true)
                }
            }
            Spacer(minLength: 4)
            SettingsNoticePillButton(
                title: L("Dismiss"),
                foreground: .secondary,
                baseOpacity: 0.06
            ) {
                performSettingsMicroAction(reduceMotion: reduceMotion) {
                    store.dismissExchangeRateRefreshError()
                }
            }
        }
    }

    private func currencyMenuItems(
        preferred: PreferredCurrency,
        autoResolved: SubscriptionCurrency
    ) -> [NativeMenuItem] {
        var items: [NativeMenuItem] = [
            NativeMenuItem(
                title: "\(L("Auto")) (\(autoResolved.isoCode) · \(autoResolved.displaySymbol))",
                isSelected: preferred.isAuto
            ) {
                store.setPreferredCurrency(.auto)
            },
            .separator
        ]
        for currency in SubscriptionCurrency.allCases {
            items.append(
                NativeMenuItem(
                    title: currency.menuLabel,
                    isSelected: preferred == .fixed(currency)
                ) {
                    store.setPreferredCurrency(.fixed(currency))
                }
            )
        }
        return items
    }
}
