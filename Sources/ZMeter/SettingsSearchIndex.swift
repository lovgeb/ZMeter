import Foundation
import ZMeterCore

/// Indexed Settings search result spanning tabs, section cards, and providers/CLI aliases.
struct SettingsSearchResult: Identifiable, Equatable, Hashable, Sendable {
    enum Kind: Equatable, Hashable, Sendable {
        case section
        case provider
    }

    let id: String
    let kind: Kind
    let title: String
    let subtitle: String?
    let tab: SettingsTab
    let anchor: SettingsSectionAnchor
    let providerKey: String?
}

/// Accent-insensitive, case-insensitive Settings search index across tabs, sections,
/// provider display names, provider IDs, and CLI aliases.
enum SettingsSearchIndex {
    struct Entry {
        let id: String
        let kind: SettingsSearchResult.Kind
        let title: String
        let subtitle: String?
        let tab: SettingsTab
        let anchor: SettingsSectionAnchor
        let providerKey: String?
        let normalizedTokens: [String]
        let normalizedTitle: String
    }

    private struct ScoredResult {
        let score: Int
        let index: Int
        let result: SettingsSearchResult
    }

    /// Normalizes text for case-insensitive and accent-insensitive matching.
    static func normalize(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
    }

    static func search(
        query: String,
        customProviders: [CustomProviderEntry] = [],
        detectedQuotas: [ProviderQuota] = [],
        hasHiddenProviders: Bool = false,
        chinese: Bool = prefersChinese
    ) -> [SettingsSearchResult] {
        let normalizedQuery = normalize(query)
        guard !normalizedQuery.isEmpty else { return [] }
        let queryTerms = normalizedQuery.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !queryTerms.isEmpty else { return [] }

        let entries = buildEntries(
            customProviders: customProviders,
            detectedQuotas: detectedQuotas,
            hasHiddenProviders: hasHiddenProviders,
            chinese: chinese
        )

        var scored: [ScoredResult] = []
        for (idx, entry) in entries.enumerated() {
            guard let score = matchScore(entry: entry, queryTerms: queryTerms, fullQuery: normalizedQuery) else {
                continue
            }
            let result = SettingsSearchResult(
                id: entry.id,
                kind: entry.kind,
                title: entry.title,
                subtitle: entry.subtitle,
                tab: entry.tab,
                anchor: entry.anchor,
                providerKey: entry.providerKey
            )
            scored.append(ScoredResult(score: score, index: idx, result: result))
        }

        return scored
            .sorted { lhs, rhs in
                lhs.score != rhs.score ? lhs.score < rhs.score : lhs.index < rhs.index
            }
            .map(\.result)
    }

    private static func matchScore(entry: Entry, queryTerms: [String], fullQuery: String) -> Int? {
        for term in queryTerms {
            let matched = entry.normalizedTokens.contains { $0.contains(term) }
            if !matched {
                return nil
            }
        }
        if entry.normalizedTitle == fullQuery { return 0 }
        if entry.normalizedTitle.hasPrefix(fullQuery) { return 1 }
        if entry.normalizedTokens.contains(where: { $0 == fullQuery }) { return 2 }
        if entry.normalizedTitle.contains(fullQuery) { return 3 }
        if entry.normalizedTokens.contains(where: { $0.hasPrefix(fullQuery) }) { return 4 }
        return 5
    }

    private static func buildEntries(
        customProviders: [CustomProviderEntry],
        detectedQuotas: [ProviderQuota],
        hasHiddenProviders: Bool,
        chinese: Bool
    ) -> [Entry] {
        var entries = sectionEntries(hasHiddenProviders: hasHiddenProviders, chinese: chinese)
        entries.append(
            contentsOf: providerEntries(
                customProviders: customProviders,
                detectedQuotas: detectedQuotas,
                chinese: chinese
            )
        )
        return entries
    }
}

private extension SettingsSearchIndex {
    struct SectionSpec {
        let anchor: SettingsSectionAnchor
        let title: String
        let keywords: [String]
    }

    static func generalSectionSpecs(chinese: Bool) -> [SectionSpec] {
        [
            SectionSpec(
                anchor: .general,
                title: L("General", chinese: chinese),
                keywords: [
                    "General", L("General", chinese: true),
                    "Launch at Login", L("Launch at Login", chinese: true),
                    "Global Shortcut", L("Global Shortcut", chinese: true),
                    "Cycle Provider", L("Cycle Provider", chinese: true),
                    "hotkey", "shortcut",
                    "Language", L("Language", chinese: true),
                    "Refresh", L("Refresh", chinese: true),
                    "Currency", L("Currency", chinese: true),
                    "Provider status checks", L("Provider status checks", chinese: true),
                    "Hide personal info", L("Hide personal info", chinese: true)
                ]
            ),
            SectionSpec(
                anchor: .paceSchedule,
                title: L("PACE SCHEDULE", chinese: chinese),
                keywords: ["Pace Schedule", L("PACE SCHEDULE", chinese: true), "quota pace", "schedule"]
            ),
            SectionSpec(
                anchor: .spendBudget,
                title: L("SPEND BUDGET", chinese: chinese),
                keywords: [
                    "Spend Budget", L("SPEND BUDGET", chinese: true),
                    "budget", "daily cap", "monthly cap",
                    "Budget notifications", L("Budget notifications", chinese: true),
                    "alerts", "notifications"
                ]
            ),
            SectionSpec(
                anchor: .keepAwake,
                title: L("Keep Awake", chinese: chinese),
                keywords: ["Keep Awake", L("Keep Awake", chinese: true), "sleep", "caffeinate", "display sleep"]
            )
        ]
    }

    static func menuBarSectionSpecs(hasHiddenProviders: Bool, chinese: Bool) -> [SectionSpec] {
        var specs: [SectionSpec] = [
            SectionSpec(
                anchor: .menuBar,
                title: L("Menu Bar", chinese: chinese),
                keywords: [
                    "Menu Bar", L("Menu Bar", chinese: true),
                    "Quota", "Remaining", "Used", "Readout", "Reset time", "Default style",
                    "rings", "bars", "layout", "merged", "stacked", "separate"
                ]
            ),
            SectionSpec(
                anchor: .popoverHeader,
                title: L("POPOVER HEADER", chinese: chinese),
                keywords: ["Popover Header", L("POPOVER HEADER", chinese: true), "Today card", "supplementary"]
            )
        ]
        if hasHiddenProviders {
            specs.append(
                SectionSpec(
                    anchor: .hiddenProviders,
                    title: L("HIDDEN PROVIDERS", chinese: chinese),
                    keywords: ["Hidden Providers", L("HIDDEN PROVIDERS", chinese: true), "unhide", "hidden"]
                )
            )
        }
        return specs
    }

    static func providerSectionSpecs(chinese: Bool) -> [SectionSpec] {
        [
            SectionSpec(
                anchor: .keychainAccess,
                title: L("KEYCHAIN ACCESS", chinese: chinese),
                keywords: ["Keychain Access", L("KEYCHAIN ACCESS", chinese: true), "disable keychain", "credentials"]
            ),
            SectionSpec(
                anchor: .providersAndKeys,
                title: L("PROVIDERS & KEYS", chinese: chinese),
                keywords: ["Providers", L("Providers", chinese: true), "Providers & Keys", "API key", "OAuth"]
            ),
            SectionSpec(
                anchor: .accountProfiles,
                title: L("ACCOUNT PROFILES", chinese: chinese),
                keywords: ["Account Profiles", L("ACCOUNT PROFILES", chinese: true), "multi-account", "profile"]
            ),
            SectionSpec(
                anchor: .localRuntimes,
                title: L("LOCAL RUNTIMES", chinese: chinese),
                keywords: ["Local Runtimes", L("LOCAL RUNTIMES", chinese: true), "local llm", "endpoint"]
            )
        ]
    }

    static func advancedSectionSpecs(chinese: Bool) -> [SectionSpec] {
        [
            SectionSpec(
                anchor: .localAPI,
                title: L("LOCAL API & MCP", chinese: chinese),
                keywords: ["Local API", "MCP", "HTTP", "port", L("LOCAL API & MCP", chinese: true)]
            ),
            SectionSpec(
                anchor: .portablePreferences,
                title: L("PORTABLE PREFERENCES", chinese: chinese),
                keywords: ["Portable Preferences", L("PORTABLE PREFERENCES", chinese: true), "export", "import", "json"]
            ),
            SectionSpec(
                anchor: .localExtensions,
                title: L("LOCAL EXTENSIONS", chinese: chinese),
                keywords: ["Local Extensions", L("LOCAL EXTENSIONS", chinese: true), "plugin", "extension"]
            ),
            SectionSpec(
                anchor: .customPricing,
                title: L("CUSTOM PRICING", chinese: chinese),
                keywords: [
                    "Custom Pricing",
                    L("CUSTOM PRICING", chinese: true),
                    "pricing",
                    "cost",
                    "rates",
                    "models.dev",
                    "live pricing",
                    "auto-sync",
                    "实时定价",
                    "自动同步"
                ]
            )
        ]
    }

    static func sectionEntries(hasHiddenProviders: Bool, chinese: Bool) -> [Entry] {
        let specs = generalSectionSpecs(chinese: chinese)
            + menuBarSectionSpecs(hasHiddenProviders: hasHiddenProviders, chinese: chinese)
            + providerSectionSpecs(chinese: chinese)
            + advancedSectionSpecs(chinese: chinese)
        return specs.map { spec in
            let tab = spec.anchor.tab
            let tokens = ([
                spec.title,
                tab.title(chinese: false),
                tab.title(chinese: true),
                spec.anchor.rawValue
            ] + spec.keywords).map(normalize).filter { !$0.isEmpty }
            return Entry(
                id: "section:\(spec.anchor.rawValue)",
                kind: .section,
                title: spec.title,
                subtitle: tab.title(chinese: chinese),
                tab: tab,
                anchor: spec.anchor,
                providerKey: nil,
                normalizedTokens: tokens,
                normalizedTitle: normalize(spec.title)
            )
        }
    }

    static func catalogProviderEntry(
        _ catalogEntry: ProviderCatalogEntry,
        isLocalRuntime: Bool,
        chinese: Bool
    ) -> Entry {
        let anchor: SettingsSectionAnchor = isLocalRuntime ? .localRuntimes : .providersAndKeys
        let displayName = catalogEntry.displayName(chinese: chinese)
        let subtitleParts = ([catalogEntry.key] + catalogEntry.agentIDs + catalogEntry.searchAliases)
            .filter { !$0.isEmpty }
        let uniqueAliases = Array(NSOrderedSet(array: subtitleParts).compactMap { $0 as? String }.prefix(3))
        let rawTokens = [
            catalogEntry.key,
            catalogEntry.iconClientID,
            catalogEntry.displayName(chinese: false),
            catalogEntry.displayName(chinese: true),
            QuotaParser.displayName(forProvider: catalogEntry.key),
            AgentNaming.displayName(for: catalogEntry.key),
            anchor.tab.title(chinese: false),
            anchor.tab.title(chinese: true)
        ] + catalogEntry.agentIDs + catalogEntry.searchAliases
        return Entry(
            id: "provider:\(catalogEntry.key)",
            kind: .provider,
            title: displayName,
            subtitle: uniqueAliases.joined(separator: " · "),
            tab: anchor.tab,
            anchor: anchor,
            providerKey: isLocalRuntime ? nil : catalogEntry.key,
            normalizedTokens: rawTokens.map(normalize).filter { !$0.isEmpty },
            normalizedTitle: normalize(displayName)
        )
    }

    static func providerEntries(
        customProviders: [CustomProviderEntry],
        detectedQuotas: [ProviderQuota],
        chinese: Bool
    ) -> [Entry] {
        let localRuntimeKeys = Set(ProviderCatalog.localRuntimeEntries.map(\.key))
        var seenKeys = Set<String>()
        var entries: [Entry] = []

        for item in ProviderCatalog.allEntries where seenKeys.insert(item.key).inserted {
            entries.append(
                catalogProviderEntry(item, isLocalRuntime: localRuntimeKeys.contains(item.key), chinese: chinese)
            )
        }
        for custom in customProviders where seenKeys.insert(custom.key).inserted {
            let tokens = [custom.displayName, custom.key, "custom"].map(normalize).filter { !$0.isEmpty }
            entries.append(
                Entry(
                    id: "provider:\(custom.key)",
                    kind: .provider,
                    title: custom.displayName,
                    subtitle: custom.key,
                    tab: .providers,
                    anchor: .providersAndKeys,
                    providerKey: custom.key,
                    normalizedTokens: tokens,
                    normalizedTitle: normalize(custom.displayName)
                )
            )
        }
        for quota in detectedQuotas where seenKeys.insert(quota.canonicalKey).inserted {
            let name = QuotaParser.displayName(forProvider: quota.canonicalKey)
            let tokens = [name, quota.provider, quota.canonicalKey, quota.accountKey]
                .map(normalize)
                .filter { !$0.isEmpty }
            entries.append(
                Entry(
                    id: "provider:\(quota.canonicalKey)",
                    kind: .provider,
                    title: name,
                    subtitle: quota.canonicalKey,
                    tab: .providers,
                    anchor: .providersAndKeys,
                    providerKey: quota.canonicalKey,
                    normalizedTokens: tokens,
                    normalizedTitle: normalize(name)
                )
            )
        }
        return entries
    }
}
