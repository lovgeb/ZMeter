import Foundation

extension StatusBarQuotaMode {
    static func resolveAutoLimiting(
        from quotas: [ProviderQuota],
        settings: QuotaDisplaySettings,
        previousLimitingSelection: LimitingQuotaSelection?,
        now: Date
    ) -> StatusBarQuotaMode {
        let selection = LimitingQuotaSelector.select(
            from: quotas,
            hiddenProviderKeys: settings.hiddenProviderKeys,
            previous: previousLimitingSelection,
            now: now,
            paceSchedule: settings.paceSchedule
        )
        let matched = selection.flatMap { sel in
            quotas.first(where: { $0.accountKey == sel.providerKey })
        }
        let items: [StatusBarQuotaItem] = if let selection, let matched {
            [
                StatusBarQuotaItem(
                    quota: matched,
                    style: settings.resolvedStyle(forProvider: matched.accountKey),
                    limitingWindow: selection.window
                )
            ]
        } else {
            []
        }
        return StatusBarQuotaMode(
            items: items,
            placeholderStyle: settings.defaultProviderStyle,
            quotaOrientation: settings.quotaOrientation,
            paceSchedule: settings.paceSchedule,
            limitingSelection: items.isEmpty ? nil : selection
        )
    }

    static func resolveFrontmostQuota(
        from quotas: [ProviderQuota],
        settings: QuotaDisplaySettings,
        frontmostProviderKey: String?
    ) -> ProviderQuota? {
        guard let rawKey = frontmostProviderKey else { return nil }
        let targetKey = QuotaParser.canonicalKey(for: rawKey)
        guard !targetKey.isEmpty else { return nil }

        let hiddenSet = Set(settings.hiddenProviderKeys)
        let matching = quotas.filter { quota in
            quota.hasWindowQuota
                && !hiddenSet.contains(quota.accountKey)
                && !hiddenSet.contains(quota.canonicalKey)
                && (quota.accountKey == targetKey || quota.canonicalKey == targetKey)
        }
        guard !matching.isEmpty else { return nil }

        for pinnedKey in settings.statusBarProviderKeys {
            if let pinnedMatch = matching.first(where: { $0.accountKey == pinnedKey }) {
                return pinnedMatch
            }
        }
        if let primaryMatch = matching.first(where: { $0.accountKey == targetKey }) {
            return primaryMatch
        }
        return matching.first
    }
}
