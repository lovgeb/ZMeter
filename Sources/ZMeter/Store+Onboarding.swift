import Foundation
import ZMeterCore

/// Lightweight view model representing a locally detected provider inside the
/// first-run onboarding checklist card.
struct OnboardingDetectedProviderItem: Identifiable, Equatable {
    var id: String { key }
    let key: String
    let displayName: String
    let iconClientID: String
    let isBuiltInCredentialProvider: Bool
    let isConfigured: Bool
}

extension Store {
    static let onboardingDismissedDefaultsKey = "onboardingChecklistDismissed.v1"

    /// CLI login hint displayed inside the onboarding checklist card.
    static var tokscaleLoginCommand: String {
        QuotaSource.tokscale.reauthCommand ?? "tokscale login"
    }

    /// True when the menu-bar popover should auto-open once on first launch to
    /// present the guided setup checklist (no cached snapshot and not dismissed).
    var shouldAutoOpenFirstRunOnboarding: Bool {
        snapshot == nil && !isOnboardingDismissed
    }

    /// Persists onboarding checklist dismissal so subsequent launches with no
    /// cached snapshot do not auto-open the popover.
    func dismissOnboarding() {
        defaults.set(true, forKey: Self.onboardingDismissedDefaultsKey)
        if !isOnboardingDismissed {
            isOnboardingDismissed = true
        }
    }

    /// Clears persisted onboarding dismissal so the user can reopen the setup
    /// checklist from the empty popover state.
    func resetOnboardingDismissal() {
        defaults.removeObject(forKey: Self.onboardingDismissedDefaultsKey)
        if isOnboardingDismissed {
            isOnboardingDismissed = false
        }
    }

    /// Opens Settings directly on the Providers tab with the requested provider's
    /// credential editor expanded.
    func openProviderSetup(forProvider providerKey: String) {
        let normalized = ProviderCatalog.normalizeProviderKey(providerKey)
        if !normalized.isEmpty {
            settingsExpandedProviderKey = normalized
        }
        openSettings(tab: .providers)
    }

    /// Copies the CLI sign-in command (`tokscale login`) to the system pasteboard.
    func copyTokscaleLoginCommand() {
        copyToPasteboard(Self.tokscaleLoginCommand)
    }

    /// Builds the deterministically sorted list of locally detected catalog
    /// providers for the inline onboarding checklist.
    func onboardingDetectedProviders(chinese: Bool = prefersChinese) -> [OnboardingDetectedProviderItem] {
        let detectedKeys = detectedCatalogProviderKeys()
        guard !detectedKeys.isEmpty else { return [] }

        let quotaKeys = Set(quotas.map { ProviderCatalog.normalizeProviderKey($0.canonicalKey) })
        let items: [OnboardingDetectedProviderItem] = ProviderCatalog.allEntries.compactMap { entry in
            guard detectedKeys.contains(entry.key) else { return nil }
            let hasCredential = keySource(forProvider: entry.key) != .none
            let hasLiveQuota = quotaKeys.contains(entry.key)
            return OnboardingDetectedProviderItem(
                key: entry.key,
                displayName: entry.displayName(chinese: chinese),
                iconClientID: entry.iconClientID,
                isBuiltInCredentialProvider: entry.isBuiltInCredentialProvider,
                isConfigured: hasCredential || hasLiveQuota
            )
        }

        return items.sorted { lhs, rhs in
            let lRank = onboardingSortRank(lhs)
            let rRank = onboardingSortRank(rhs)
            if lRank != rRank { return lRank < rRank }
            return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
        }
    }

    private func onboardingSortRank(_ item: OnboardingDetectedProviderItem) -> Int {
        switch (item.isConfigured, item.isBuiltInCredentialProvider) {
        case (false, true): 0
        case (false, false): 1
        case (true, true): 2
        case (true, false): 3
        }
    }
}
