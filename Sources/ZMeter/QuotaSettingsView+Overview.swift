import SwiftUI
import ZMeterCore

extension QuotaSettingsView {
    @ViewBuilder
    func popoverOverviewSettingsSection() -> some View {
        let settings = store.quotaSettings
        let restCandidates = overviewRestCandidates(settings: settings)

        SettingsGroupCard(L("ALL-PROVIDERS OVERVIEW")) {
            Toggle(L("All-Providers overview"), isOn: Binding(
                get: { store.quotaSettings.popoverOverviewEnabled },
                set: { store.setPopoverOverviewEnabled($0) }
            ))
            .labelsHidden()
            .toggleStyle(ZSwitchStyle())
            .fixedSize()
            .accessibilityLabel(L("All-Providers overview"))
        } content: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 8) {
                    Text(L("Overview style"))
                        .font(ZType.rowTitle)
                        .foregroundStyle(.primary)
                    Spacer(minLength: 6)
                    CapsuleSegmentedPicker(
                        options: PopoverQuotaOverviewStyle.allCases,
                        title: { $0.displayTitle() },
                        selection: Binding(
                            get: { store.quotaSettings.popoverOverviewStyle },
                            set: { store.setPopoverOverviewStyle($0) }
                        )
                    )
                }

                CardHairline()

                HStack(alignment: .center, spacing: 8) {
                    Text(L("Sort providers"))
                        .font(ZType.rowTitle)
                        .foregroundStyle(.primary)
                    Spacer(minLength: 6)
                    CapsuleSegmentedPicker(
                        options: QuotaProviderSortMode.allCases,
                        title: { $0.displayTitle() },
                        selection: Binding(
                            get: { store.quotaSettings.providerSortMode },
                            set: { store.setProviderSortMode($0) }
                        )
                    )
                }

                if !restCandidates.isEmpty {
                    CardHairline()
                    restWhenEmptyProvidersList(candidates: restCandidates, settings: settings)
                }
            }
        }
    }

    private func restWhenEmptyProvidersList(
        candidates: [ProviderQuota],
        settings: QuotaDisplaySettings
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L("Rest when empty"))
                    .font(ZType.rowTitle)
                    .foregroundStyle(.primary)
                Text(L("Dim depleted providers at 0% until quota recovers"))
                    .font(ZType.micro)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(spacing: 4) {
                ForEach(Array(candidates.enumerated()), id: \.element.id) { index, quota in
                    if index > 0 {
                        CardHairline()
                    }
                    restWhenEmptyRow(quota: quota, allQuotas: candidates, settings: settings)
                }
            }
        }
    }

    private func restWhenEmptyRow(
        quota: ProviderQuota,
        allQuotas: [ProviderQuota],
        settings: QuotaDisplaySettings
    ) -> some View {
        let title = quota.displayTitle(in: allQuotas, hidePersonalInfo: settings.hidePersonalInfo)
        let isEnabled = settings.isRestWhenEmptyEnabled(forProvider: quota.accountKey)
        return HStack(alignment: .center, spacing: 8) {
            Text(title)
                .font(ZType.captionMedium)
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer(minLength: 6)
            Toggle(title, isOn: Binding(
                get: { isEnabled },
                set: { store.setRestWhenEmpty($0, forProvider: quota.accountKey) }
            ))
            .labelsHidden()
            .toggleStyle(ZSwitchStyle())
            .fixedSize()
            .accessibilityLabel("\(L("Rest when empty")) \(title)")
        }
        .hoverRowHighlight()
    }

    private func overviewRestCandidates(settings: QuotaDisplaySettings) -> [ProviderQuota] {
        var seen = Set<String>()
        return store.quotas.filter { quota in
            guard !settings.isProviderHidden(quota.accountKey),
                  settings.supportsRestWhenEmpty(for: quota) else { return false }
            return seen.insert(quota.accountKey).inserted
        }
    }
}
