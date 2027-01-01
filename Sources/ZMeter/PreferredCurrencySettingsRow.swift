import SwiftUI
import ZMeterCore

/// General settings row for selecting the preferred display currency (`Auto` or explicit ISO 4217)
/// alongside daily exchange-rate freshness metadata and a manual refresh button.
struct PreferredCurrencySettingsRow: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var usageStore: UsageStore
    @EnvironmentObject var quotaStore: QuotaStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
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
                    performMicroAction {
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
        let criticalColor = ZColor.critical(
            for: colorScheme,
            contrast: colorSchemeContrast,
            preferences: quotaStore.quotaSettings.statusColors
        )
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return VStack(alignment: .leading, spacing: 6) {
            exchangeRateFailureHeader(failure: failure, criticalColor: criticalColor)
            HStack(alignment: .center, spacing: 6) {
                failureActionButton(title: L("Retry"), isDisabled: usageStore.isRefreshingExchangeRates) {
                    performMicroAction { store.maybeRefreshExchangeRates(force: true) }
                }
                Spacer(minLength: 4)
                failureActionButton(title: L("Dismiss"), foreground: .secondary, baseOpacity: 0.06) {
                    performMicroAction { store.dismissExchangeRateRefreshError() }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(criticalColor.opacity(colorScheme == .dark ? 0.12 : 0.08), in: shape)
        .overlay { shape.strokeBorder(criticalColor.opacity(colorScheme == .dark ? 0.28 : 0.22), lineWidth: 0.5) }
    }

    private func exchangeRateFailureHeader(
        failure: ExchangeRateRefreshFailure,
        criticalColor: Color
    ) -> some View {
        let detail = failure.localizedMessage(
            usingFallback: usageStore.exchangeRates.source == .bundledFallback
        )
        return HStack(alignment: .top, spacing: 5) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(criticalColor)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(L("Exchange rate refresh failed"))
                    .font(ZType.microSemibold)
                    .foregroundStyle(criticalColor)
                Text(detail)
                    .font(ZType.micro)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func failureActionButton(
        title: String,
        foreground: Color = .primary,
        baseOpacity: Double = 0.10,
        isDisabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(ZType.microMedium)
                .foregroundStyle(foreground)
        }
        .buttonStyle(
            HoverPillButtonStyle(
                horizontalPadding: 7,
                verticalPadding: 3,
                cornerRadius: 999,
                baseOpacity: baseOpacity
            )
        )
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.55 : 1.0)
    }

    private func performMicroAction(_ action: () -> Void) {
        if let anim = ZMotion.micro(reduceMotion: reduceMotion) {
            withAnimation(anim, action)
        } else {
            action()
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
