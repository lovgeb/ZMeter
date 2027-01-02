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
    struct Entry: Sendable {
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

    struct StaticIndex: Sendable {
        let sectionEntriesWithoutHidden: [Entry]
        let sectionEntriesWithHidden: [Entry]
        let catalogEntries: [Entry]
        let catalogKeys: Set<String>

        func sectionEntries(hasHiddenProviders: Bool) -> [Entry] {
            hasHiddenProviders ? sectionEntriesWithHidden : sectionEntriesWithoutHidden
        }
    }

    private final class StaticIndexBuildCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var counts: [Bool: Int] = [:]

        func recordBuild(chinese: Bool) {
            lock.lock()
            counts[chinese, default: 0] += 1
            lock.unlock()
        }

        func count(chinese: Bool) -> Int {
            lock.lock()
            defer { lock.unlock() }
            return counts[chinese, default: 0]
        }
    }

    private struct ScoredResult {
        let score: Int
        let index: Int
        let result: SettingsSearchResult
    }

    static let catalogKeys: Set<String> = Set(ProviderCatalog.allEntries.map(\.key))

    private static let staticIndexBuildCounter = StaticIndexBuildCounter()
    private static let englishStaticIndex = buildStaticIndex(chinese: false)
    private static let chineseStaticIndex = buildStaticIndex(chinese: true)

    static func staticIndex(chinese: Bool) -> StaticIndex {
        chinese ? chineseStaticIndex : englishStaticIndex
    }

    static func staticIndexBuildCount(chinese: Bool) -> Int {
        staticIndexBuildCounter.count(chinese: chinese)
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

        let index = staticIndex(chinese: chinese)
        let sections = index.sectionEntries(hasHiddenProviders: hasHiddenProviders)

        var scored: [ScoredResult] = []
        var entryIndex = 0

        func evaluate(_ entry: Entry) {
            let currentIndex = entryIndex
            entryIndex += 1
            appendScoredResult(
                for: entry,
                index: currentIndex,
                queryTerms: queryTerms,
                fullQuery: normalizedQuery,
                into: &scored
            )
        }

        for entry in sections {
            evaluate(entry)
        }
        for entry in index.catalogEntries {
            evaluate(entry)
        }

        if !customProviders.isEmpty || !detectedQuotas.isEmpty {
            var seenDynamicKeys = Set<String>()
            for custom in customProviders {
                guard !index.catalogKeys.contains(custom.key),
                      seenDynamicKeys.insert(custom.key).inserted else { continue }
                evaluate(customProviderEntry(custom))
            }
            for quota in detectedQuotas {
                guard !index.catalogKeys.contains(quota.canonicalKey),
                      seenDynamicKeys.insert(quota.canonicalKey).inserted else { continue }
                evaluate(detectedQuotaEntry(quota))
            }
        }

        return sortScoredResults(scored)
    }

    /// Uncached reference search path retained for parity and benchmark verification tests.
    static func uncachedSearch(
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

        let entries = buildUncachedEntries(
            customProviders: customProviders,
            detectedQuotas: detectedQuotas,
            hasHiddenProviders: hasHiddenProviders,
            chinese: chinese
        )

        var scored: [ScoredResult] = []
        for (idx, entry) in entries.enumerated() {
            appendScoredResult(
                for: entry,
                index: idx,
                queryTerms: queryTerms,
                fullQuery: normalizedQuery,
                into: &scored
            )
        }
        return sortScoredResults(scored)
    }

    private static func appendScoredResult(
        for entry: Entry,
        index: Int,
        queryTerms: [String],
        fullQuery: String,
        into scored: inout [ScoredResult]
    ) {
        guard let score = matchScore(entry: entry, queryTerms: queryTerms, fullQuery: fullQuery) else {
            return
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
        scored.append(ScoredResult(score: score, index: index, result: result))
    }

    private static func sortScoredResults(_ scored: [ScoredResult]) -> [SettingsSearchResult] {
        scored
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

    private static func buildUncachedEntries(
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
    static func buildStaticIndex(chinese: Bool) -> StaticIndex {
        staticIndexBuildCounter.recordBuild(chinese: chinese)

        let general = makeSectionEntries(generalSectionSpecs(chinese: chinese), chinese: chinese)
        let menuBarBase = makeSectionEntries(
            menuBarSectionSpecs(hasHiddenProviders: false, chinese: chinese),
            chinese: chinese
        )
        let hiddenProviders = makeSectionEntries([hiddenProvidersSectionSpec(chinese: chinese)], chinese: chinese)
        let providers = makeSectionEntries(providerSectionSpecs(chinese: chinese), chinese: chinese)
        let advanced = makeSectionEntries(advancedSectionSpecs(chinese: chinese), chinese: chinese)

        let sectionEntriesWithoutHidden = general + menuBarBase + providers + advanced
        let sectionEntriesWithHidden = general + menuBarBase + hiddenProviders + providers + advanced

        let (catalogEntries, catalogKeys) = buildCatalogProviderEntries(chinese: chinese)
        return StaticIndex(
            sectionEntriesWithoutHidden: sectionEntriesWithoutHidden,
            sectionEntriesWithHidden: sectionEntriesWithHidden,
            catalogEntries: catalogEntries,
            catalogKeys: catalogKeys
        )
    }

    static func catalogProviderEntry(
        _ catalogEntry: ProviderCatalogEntry,
        isLocalRuntime: Bool,
        chinese: Bool
    ) -> Entry {
        let anchor: SettingsSectionAnchor = isLocalRuntime ? .localRuntimes : .providersAndKeys
        let displayName = catalogEntry.displayName(chinese: chinese)
        var seenAliases = Set<String>()
        var uniqueAliases: [String] = []
        uniqueAliases.reserveCapacity(3)
        for candidate in [catalogEntry.key] + catalogEntry.agentIDs + catalogEntry.searchAliases {
            guard !candidate.isEmpty, seenAliases.insert(candidate).inserted else { continue }
            uniqueAliases.append(candidate)
            if uniqueAliases.count == 3 {
                break
            }
        }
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

    static func buildCatalogProviderEntries(chinese: Bool) -> (entries: [Entry], keys: Set<String>) {
        let localRuntimeKeys = Set(ProviderCatalog.localRuntimeEntries.map(\.key))
        var seenKeys = Set<String>()
        seenKeys.reserveCapacity(ProviderCatalog.allEntries.count)
        var entries: [Entry] = []
        entries.reserveCapacity(ProviderCatalog.allEntries.count)

        for item in ProviderCatalog.allEntries where seenKeys.insert(item.key).inserted {
            entries.append(
                catalogProviderEntry(item, isLocalRuntime: localRuntimeKeys.contains(item.key), chinese: chinese)
            )
        }
        return (entries, seenKeys)
    }

    static func customProviderEntry(_ custom: CustomProviderEntry) -> Entry {
        let tokens = [custom.displayName, custom.key, "custom"].map(normalize).filter { !$0.isEmpty }
        return Entry(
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
    }

    static func detectedQuotaEntry(_ quota: ProviderQuota) -> Entry {
        let name = QuotaParser.displayName(forProvider: quota.canonicalKey)
        let tokens = [name, quota.provider, quota.canonicalKey, quota.accountKey]
            .map(normalize)
            .filter { !$0.isEmpty }
        return Entry(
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
    }

    static func providerEntries(
        customProviders: [CustomProviderEntry],
        detectedQuotas: [ProviderQuota],
        chinese: Bool
    ) -> [Entry] {
        var (entries, seenKeys) = buildCatalogProviderEntries(chinese: chinese)

        for custom in customProviders where seenKeys.insert(custom.key).inserted {
            entries.append(customProviderEntry(custom))
        }
        for quota in detectedQuotas where seenKeys.insert(quota.canonicalKey).inserted {
            entries.append(detectedQuotaEntry(quota))
        }
        return entries
    }
}
