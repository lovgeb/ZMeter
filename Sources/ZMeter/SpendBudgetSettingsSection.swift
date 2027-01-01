import SwiftUI
import ZMeterCore

/// `SPEND BUDGET` settings card rendered inside the General settings tab.
/// Configures global daily and monthly USD spend caps plus per-agent monthly caps.
struct SpendBudgetSettingsSection: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var quotaStore: QuotaStore
    @EnvironmentObject var subscriptionStore: SubscriptionStore
    @EnvironmentObject var usageStore: UsageStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var dailyCapInput = ""
    @State private var monthlyCapInput = ""
    @State private var selectedAgentKey = "claude"
    @State private var agentCapInput = ""
    @State private var validationError: String?

    private var availableAgentKeys: [String] {
        var seen = Set<String>()
        var result: [String] = []
        let sources = SubscriptionSectionView.popularAgents
            + store.subscriptions.keys.sorted()
            + store.quotaSettings.agentMonthlySpendCapsUSD.keys.sorted()
        for raw in sources {
            let key = SubscriptionAttribution.canonicalKey(for: raw)
            if !key.isEmpty, seen.insert(key).inserted {
                result.append(key)
            }
        }
        return result
    }

    private var sortedAgentCaps: [(key: String, capUSD: Double)] {
        store.quotaSettings.agentMonthlySpendCapsUSD
            .map { (key: $0.key, capUSD: $0.value) }
            .sorted { $0.key < $1.key }
    }

    var body: some View {
        let currencyContext = store.currencyDisplayContext
        let isNonUSD = currencyContext.currency != .usd
        let headerBadge = isNonUSD ? "USD · ≈ \(currencyContext.currency.isoCode)" : "USD"
        let footerCaption: String = if isNonUSD {
            prefersChinese
                ? "以美元存储，按每日汇率换算为 \(currencyContext.currency.isoCode) 显示。"
                : "Stored in USD. Displayed in \(currencyContext.currency.isoCode) using daily FX rates."
        } else {
            L("Evaluated in USD against local API cost estimates.")
        }

        SettingsGroupCard(L("SPEND BUDGET")) {
            Text(headerBadge)
                .font(ZType.microMedium.monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6.5)
                .padding(.vertical, 1.5)
                .background(
                    Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.055),
                    in: Capsule()
                )
        } content: {
            capInputRow(
                title: L("Daily cap"),
                text: $dailyCapInput,
                hasValue: store.quotaSettings.dailySpendCapUSD != nil,
                onApply: { applyCap(input: $dailyCapInput) { store.setDailySpendCapUSD($0) } },
                onClear: { clearCap(input: $dailyCapInput) { store.setDailySpendCapUSD($0) } }
            )
            CardHairline()
            capInputRow(
                title: L("Monthly cap"),
                text: $monthlyCapInput,
                hasValue: store.quotaSettings.monthlySpendCapUSD != nil,
                onApply: { applyCap(input: $monthlyCapInput) { store.setMonthlySpendCapUSD($0) } },
                onClear: { clearCap(input: $monthlyCapInput) { store.setMonthlySpendCapUSD($0) } }
            )
            CardHairline()
            perAgentCapsSection()

            if let validationError {
                Text(validationError)
                    .font(ZType.micro)
                    .foregroundStyle(ZColor.warning(for: colorScheme))
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text(footerCaption)
                .font(ZType.micro)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear(perform: syncInputsFromSettings)
        .onChange(of: store.quotaSettings.dailySpendCapUSD) { _ in
            syncInputsFromSettings()
        }
        .onChange(of: store.quotaSettings.monthlySpendCapUSD) { _ in
            syncInputsFromSettings()
        }
    }
}

private extension SpendBudgetSettingsSection {
    private func capInputRow(
        title: String,
        text: Binding<String>,
        hasValue: Bool,
        onApply: @escaping () -> Void,
        onClear: @escaping () -> Void
    ) -> some View {
        let currencyContext = store.currencyDisplayContext
        let equivalentText: String? = if currencyContext.currency != .usd,
                                         let parsed = SpendBudgetSanitizer.parseCapUSD(text.wrappedValue)
        {
            "≈ \(SpendBudgetFormatter.cap(parsed, currencyContext: currencyContext))"
        } else {
            nil
        }

        return HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 1.5) {
                Text(title)
                    .font(ZType.rowTitle)
                    .foregroundStyle(.primary)
                if let equivalentText {
                    Text(equivalentText)
                        .font(ZType.micro.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 6)
            HStack(spacing: 6) {
                SettingsMonospacedTextField(
                    placeholder: L("No limit"),
                    text: text,
                    accessibilityLabel: title,
                    onSubmit: onApply
                )
                applyPillButton(action: onApply)
                if hasValue {
                    Button(action: onClear) {
                        Text(L("Clear"))
                            .font(ZType.microMedium)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(HoverPillButtonStyle(
                        horizontalPadding: 7,
                        verticalPadding: 4,
                        cornerRadius: 999,
                        baseOpacity: 0.06
                    ))
                    .accessibilityLabel(AccessibilityDescriptors.clearCapLabel(for: title))
                }
            }
        }
        .hoverRowHighlight()
    }

    private func perAgentCapsSection() -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("Per-agent monthly caps"))
                .font(ZType.rowTitle)
                .foregroundStyle(.primary)

            if !sortedAgentCaps.isEmpty {
                VStack(spacing: 4) {
                    ForEach(sortedAgentCaps, id: \.key) { item in
                        agentCapRow(agentKey: item.key, capUSD: item.capUSD)
                    }
                }
            }

            HStack(alignment: .center, spacing: 6) {
                Picker("", selection: $selectedAgentKey) {
                    ForEach(availableAgentKeys, id: \.self) { key in
                        Text(AgentStyle.displayName(for: key)).tag(key)
                    }
                }
                .pickerStyle(.menu)
                .accessibleLabeledControl(L("Agent"))
                .controlSize(.small)
                .frame(maxWidth: 130, alignment: .leading)

                Spacer(minLength: 4)
                SettingsMonospacedTextField(
                    placeholder: "$50",
                    text: $agentCapInput,
                    accessibilityLabel: AccessibilityDescriptors.agentCapFieldLabel(
                        for: AgentStyle.displayName(for: selectedAgentKey)
                    ),
                    onSubmit: applyAgentCap
                )
                applyPillButton(action: applyAgentCap)
            }

            if store.currencyDisplayContext.currency != .usd,
               let parsedAgentCap = SpendBudgetSanitizer.parseCapUSD(agentCapInput)
            {
                let localCap = SpendBudgetFormatter.cap(
                    parsedAgentCap,
                    currencyContext: store.currencyDisplayContext
                )
                Text("≈ \(localCap)/mo")
                    .font(ZType.micro.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }

    private func agentCapRow(agentKey: String, capUSD: Double) -> some View {
        let currencyContext = store.currencyDisplayContext
        let baseCap = "\(SpendBudgetFormatter.capUSD(capUSD))/mo"
        let capLabel: String = if currencyContext.currency != .usd {
            "\(baseCap) (≈ \(SpendBudgetFormatter.cap(capUSD, currencyContext: currencyContext)))"
        } else {
            baseCap
        }

        return HStack(alignment: .center, spacing: 8) {
            AgentIconView(
                clientID: agentKey,
                size: 16,
                ringColor: Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.14)
            )
            Text(AgentStyle.displayName(for: agentKey))
                .font(ZType.rowTitle)
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer(minLength: 4)
            Text(capLabel)
                .font(ZType.microMedium.monospacedDigit())
                .foregroundStyle(.secondary)
            Button {
                withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                    validationError = nil
                    store.setAgentMonthlySpendCapUSD(nil, forAgent: agentKey)
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(HoverPillButtonStyle(
                horizontalPadding: 5,
                verticalPadding: 3,
                cornerRadius: 999,
                baseOpacity: 0.06
            ))
            .accessibleIconButton(
                AccessibilityDescriptors.clearCapLabel(for: AgentStyle.displayName(for: agentKey))
            )
        }
        .hoverRowHighlight()
    }

    private func applyPillButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(L("Apply"))
                .font(ZType.microSemibold)
                .foregroundStyle(.primary)
        }
        .buttonStyle(HoverPillButtonStyle(
            horizontalPadding: 9,
            verticalPadding: 4,
            cornerRadius: 999,
            baseOpacity: 0.10
        ))
    }

    private func syncInputsFromSettings() {
        dailyCapInput = Self.formatEditableCap(store.quotaSettings.dailySpendCapUSD)
        monthlyCapInput = Self.formatEditableCap(store.quotaSettings.monthlySpendCapUSD)
    }

    private func applyCap(input: Binding<String>, setCap: (Double?) -> Void) {
        var inputText = input.wrappedValue
        var error = validationError
        Self.applyCap(input: &inputText, validationError: &error, setCap: setCap)
        input.wrappedValue = inputText
        validationError = error
    }

    private func clearCap(input: Binding<String>, setCap: (Double?) -> Void) {
        var inputText = input.wrappedValue
        var error = validationError
        Self.clearCap(input: &inputText, validationError: &error, setCap: setCap)
        input.wrappedValue = inputText
        validationError = error
    }

    private func applyAgentCap() {
        let trimmed = agentCapInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = SpendBudgetSanitizer.parseCapUSD(trimmed) else {
            validationError = L("Enter a positive USD amount (e.g. 100) or leave blank to clear.")
            return
        }
        validationError = nil
        withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
            store.setAgentMonthlySpendCapUSD(parsed, forAgent: selectedAgentKey)
        }
        agentCapInput = ""
    }
}

extension SpendBudgetSettingsSection {
    static func formatEditableCap(_ value: Double?) -> String {
        guard let value = SpendBudgetSanitizer.sanitizeCapUSD(value) else { return "" }
        let whole = value.rounded()
        if abs(value - whole) < 0.005 {
            return String(format: "%.0f", whole)
        }
        return String(format: "%.2f", value)
    }

    static func applyCap(
        input: inout String,
        validationError: inout String?,
        setCap: (Double?) -> Void
    ) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            clearCap(input: &input, validationError: &validationError, setCap: setCap)
            return
        }
        guard let parsed = SpendBudgetSanitizer.parseCapUSD(trimmed) else {
            validationError = L("Enter a positive USD amount (e.g. 100) or leave blank to clear.")
            return
        }
        validationError = nil
        setCap(parsed)
        input = formatEditableCap(parsed)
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
}
