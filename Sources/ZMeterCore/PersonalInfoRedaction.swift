import Foundation

/// Shared display-redaction helpers used across the popover, tooltips,
/// VoiceOver labels, and Settings whenever `QuotaDisplaySettings.hidePersonalInfo`
/// is enabled. Never mutates stored labels, plans, project histories, or paths.
public enum PersonalInfoRedaction {
    /// Returns the display title for `quota`.
    /// When `hidePersonalInfo` is `true`, strips `accountLabel`: returns `quota.provider`
    /// alone when one account exists for that provider, or `"\(quota.provider) #\(index)"`
    /// (1-based stable index) when multiple accounts share the same provider.
    public static func displayTitle(
        for quota: ProviderQuota,
        in allQuotas: [ProviderQuota],
        hidePersonalInfo: Bool
    ) -> String {
        guard hidePersonalInfo else {
            return quota.displayTitle
        }
        let targetProvider = normalizedProviderKey(for: quota)
        var seenAccountKeys = Set<String>()
        var sameProviderAccountKeys: [String] = []
        for candidate in allQuotas where normalizedProviderKey(for: candidate) == targetProvider {
            let key = candidate.accountKey
            if seenAccountKeys.insert(key).inserted {
                sameProviderAccountKeys.append(key)
            }
        }
        if sameProviderAccountKeys.count <= 1 {
            return quota.provider
        }
        guard let index = sameProviderAccountKeys.firstIndex(of: quota.accountKey) else {
            return quota.provider
        }
        return "\(quota.provider) #\(index + 1)"
    }

    /// Returns `quota.plan` when non-empty and redaction is off, or `nil` when redacted.
    public static func visiblePlan(
        for quota: ProviderQuota,
        hidePersonalInfo: Bool
    ) -> String? {
        guard !hidePersonalInfo, !quota.plan.isEmpty else {
            return nil
        }
        return quota.plan
    }

    /// Formats a provider header combining `displayTitle(for:in:hidePersonalInfo:)`
    /// with the optional `plan` suffix when redaction is off.
    public static func headerTitle(
        for quota: ProviderQuota,
        in allQuotas: [ProviderQuota],
        hidePersonalInfo: Bool
    ) -> String {
        let title = displayTitle(for: quota, in: allQuotas, hidePersonalInfo: hidePersonalInfo)
        if let plan = visiblePlan(for: quota, hidePersonalInfo: hidePersonalInfo) {
            return "\(title) · \(plan)"
        }
        return title
    }

    /// Returns the display title for a `LimitingQuotaSelection`'s provider key.
    public static func limitingProviderName(
        providerKey: String,
        fallbackName: String,
        in allQuotas: [ProviderQuota],
        hidePersonalInfo: Bool
    ) -> String {
        guard hidePersonalInfo else {
            return fallbackName
        }
        if let matched = allQuotas.first(where: { $0.accountKey == providerKey }) {
            return displayTitle(for: matched, in: allQuotas, hidePersonalInfo: true)
        }
        let canonical = QuotaParser.canonicalKey(for: providerKey)
        return canonical.isEmpty ? fallbackName : QuotaParser.displayName(forProvider: canonical)
    }

    /// Returns the display title for an `AccountProfile` row in Settings.
    /// Masks custom labels while keeping multiple profiles for the same provider
    /// distinguishable via 1-based positional indices.
    public static func displayTitle(
        for profile: AccountProfile,
        in allProfiles: [AccountProfile],
        hidePersonalInfo: Bool
    ) -> String {
        guard hidePersonalInfo else {
            return profile.displayTitle
        }
        let baseName = QuotaParser.displayName(forProvider: profile.providerKey)
        let sameProvider = allProfiles.filter { $0.providerKey == profile.providerKey }
        if sameProvider.count <= 1 {
            return baseName
        }
        guard let index = sameProvider.firstIndex(where: { $0.id == profile.id }) else {
            return baseName
        }
        return "\(baseName) #\(index + 1)"
    }

    /// Returns a display name for a raw `accountKey` when no live `ProviderQuota` is present.
    public static func displayName(
        forAccountKey accountKey: String,
        profiles: [AccountProfile],
        hidePersonalInfo: Bool
    ) -> String {
        guard hidePersonalInfo else {
            return QuotaParser.displayName(forAccountKey: accountKey, profiles: profiles)
        }
        let normalized = QuotaParser.accountKey(for: accountKey)
        if let profile = profiles.first(where: { $0.accountKey == normalized }) {
            return displayTitle(for: profile, in: profiles, hidePersonalInfo: true)
        }
        return QuotaParser.displayName(forProvider: QuotaParser.providerKey(fromAccountKey: normalized))
    }

    /// Returns the display title for a `ProjectPeriodUsage` row.
    /// Keeps `Unattributed` visible; when `hidePersonalInfo` is `true`, replaces local
    /// repository names with neutral positional labels such as `"Project 1"` / `"项目 1"`.
    public static func projectDisplayTitle(
        for project: ProjectPeriodUsage,
        position: Int,
        hidePersonalInfo: Bool,
        chinese: Bool = prefersChinese
    ) -> String {
        projectLabel(
            project.name,
            isUnattributed: project.isUnattributed,
            position: position,
            hidePersonalInfo: hidePersonalInfo,
            chinese: chinese
        )
    }

    /// Returns the display label for a project name string.
    /// Keeps `Unattributed` visible; when `hidePersonalInfo` is `true`, replaces local
    /// repository names with neutral positional labels such as `"Project 1"` / `"项目 1"`.
    public static func projectLabel(
        _ name: String,
        isUnattributed: Bool = false,
        position: Int = 1,
        hidePersonalInfo: Bool,
        chinese: Bool = prefersChinese
    ) -> String {
        if isUnattributed {
            return L("Unattributed", chinese: chinese)
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "Unattributed" || trimmed == L("Unattributed", chinese: true) {
            return L("Unattributed", chinese: chinese)
        }
        guard !trimmed.isEmpty, hidePersonalInfo else {
            return name
        }
        return String(format: L("Project %d", chinese: chinese), max(1, position))
    }

    /// Returns the display label for a Git branch name.
    /// When `hidePersonalInfo` is `true`, replaces raw branch names with neutral
    /// positional labels such as `"Branch 1"` / `"分支 1"`.
    public static func branchDisplayTitle(
        _ branch: String,
        position: Int = 1,
        hidePersonalInfo: Bool,
        chinese: Bool = prefersChinese
    ) -> String {
        let trimmed = branch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, hidePersonalInfo else {
            return branch
        }
        return String(format: L("Branch %d", chinese: chinese), max(1, position))
    }

    /// Returns the display path for an account profile's config folder.
    public static func configFolderDisplayPath(
        _ path: String,
        abbreviate: (String) -> String,
        hidePersonalInfo: Bool,
        chinese: Bool = prefersChinese
    ) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return L("No folder selected", chinese: chinese)
        }
        if hidePersonalInfo {
            return L("Hidden folder", chinese: chinese)
        }
        return abbreviate(trimmed)
    }

    private static func normalizedProviderKey(for quota: ProviderQuota) -> String {
        quota.canonicalKey.isEmpty ? QuotaParser.canonicalKey(for: quota.provider) : quota.canonicalKey
    }
}

public extension ProviderQuota {
    func displayTitle(in allQuotas: [ProviderQuota], hidePersonalInfo: Bool) -> String {
        PersonalInfoRedaction.displayTitle(for: self, in: allQuotas, hidePersonalInfo: hidePersonalInfo)
    }

    func headerTitle(in allQuotas: [ProviderQuota], hidePersonalInfo: Bool) -> String {
        PersonalInfoRedaction.headerTitle(for: self, in: allQuotas, hidePersonalInfo: hidePersonalInfo)
    }

    func visiblePlan(hidePersonalInfo: Bool) -> String? {
        PersonalInfoRedaction.visiblePlan(for: self, hidePersonalInfo: hidePersonalInfo)
    }
}

public extension QuotaDisplaySettings {
    mutating func setHidePersonalInfo(_ hidden: Bool) {
        hidePersonalInfo = hidden
    }
}
