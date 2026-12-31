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

/// Live monitoring state for a detected local LLM runtime in the onboarding checklist.
enum OnboardingLocalRuntimeStatus: Equatable, Sendable {
    case running
    case monitored
    case paused
}

/// Lightweight view model representing a detected local LLM runtime inside the
/// dedicated `LOCAL RUNTIMES` subsection of the onboarding checklist card.
struct OnboardingLocalRuntimeItem: Identifiable, Equatable {
    var id: String { kind.rawValue }
    let kind: LocalRuntimeKind
    let displayName: String
    let iconClientID: String
    let status: OnboardingLocalRuntimeStatus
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
    /// credential editor expanded. Local runtimes route to `LOCAL RUNTIMES` instead.
    func openProviderSetup(forProvider providerKey: String) {
        let normalized = ProviderCatalog.normalizeProviderKey(providerKey)
        if LocalRuntimeKind(rawValue: normalized) != nil {
            openLocalRuntimesSettings()
            return
        }
        if !normalized.isEmpty {
            settingsExpandedProviderKey = normalized
        }
        openSettings(tab: .providers)
    }

    /// Opens Settings directly on the Providers tab focused on `LocalRuntimesSettingsSection`.
    func openLocalRuntimesSettings() {
        settingsExpandedProviderKey = nil
        openSettings(tab: .providers, section: .localRuntimes)
    }

    /// Copies the CLI sign-in command (`tokscale login`) to the system pasteboard.
    func copyTokscaleLoginCommand() {
        copyToPasteboard(Self.tokscaleLoginCommand)
    }

    /// Builds the deterministically sorted list of locally detected cloud/agent catalog
    /// providers (excluding local LLM runtimes) for the inline onboarding checklist.
    func onboardingDetectedProviders(chinese: Bool = prefersChinese) -> [OnboardingDetectedProviderItem] {
        let detectedKeys = detectedCatalogProviderKeys()
        guard !detectedKeys.isEmpty else { return [] }

        let localRuntimeKeys = Set(ProviderCatalog.localRuntimeEntries.map(\.key))
        let quotaKeys = Set(quotas.map { ProviderCatalog.normalizeProviderKey($0.canonicalKey) })
        let items: [OnboardingDetectedProviderItem] = ProviderCatalog.allEntries.compactMap { entry in
            guard detectedKeys.contains(entry.key), !localRuntimeKeys.contains(entry.key) else {
                return nil
            }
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

    /// Builds the deterministically sorted list of detected or monitored local LLM runtimes
    /// for the dedicated `LOCAL RUNTIMES` subsection of the onboarding checklist.
    func onboardingLocalRuntimes(chinese: Bool = prefersChinese) -> [OnboardingLocalRuntimeItem] {
        let detectedKeys = detectedCatalogProviderKeys()
        let snapshotsByKind = Dictionary(
            localRuntimes.map { ($0.kind, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        let items: [OnboardingLocalRuntimeItem] = ProviderCatalog.localRuntimeEntries.compactMap { entry in
            guard let kind = LocalRuntimeKind(rawValue: entry.key) else { return nil }
            let isMonitored = isLocalRuntimeMonitored(kind)
            let isInstalled = isLocalRuntimeInstalled(kind) || detectedKeys.contains(entry.key)
            let isRunning = snapshotsByKind[kind]?.isRunning == true
            guard isInstalled || isMonitored || isRunning else { return nil }

            let status: OnboardingLocalRuntimeStatus = if !isMonitored {
                .paused
            } else if isRunning {
                .running
            } else {
                .monitored
            }

            return OnboardingLocalRuntimeItem(
                kind: kind,
                displayName: entry.displayName(chinese: chinese),
                iconClientID: entry.iconClientID,
                status: status
            )
        }

        let catalogOrder = Dictionary(
            uniqueKeysWithValues: LocalRuntimeKind.allCases.enumerated().map { ($1, $0) }
        )
        return items.sorted { lhs, rhs in
            let lRank = onboardingLocalRuntimeSortRank(lhs.status)
            let rRank = onboardingLocalRuntimeSortRank(rhs.status)
            if lRank != rRank { return lRank < rRank }
            return (catalogOrder[lhs.kind] ?? Int.max) < (catalogOrder[rhs.kind] ?? Int.max)
        }
    }

    private func onboardingLocalRuntimeSortRank(_ status: OnboardingLocalRuntimeStatus) -> Int {
        switch status {
        case .running: 0
        case .monitored: 1
        case .paused: 2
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
