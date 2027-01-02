import Foundation

public extension WidgetSnapshot {
    /// Resolves a widget's configured provider selection into an explicit state that distinguishes
    /// Follow Menu Bar, a resolved pinned provider, a hidden pinned provider, and an absent pinned provider.
    func resolveProvider(
        forProviderKey rawKey: String?,
        uncapped: Bool = false
    ) -> WidgetProviderResolution {
        guard let rawKey else {
            return .followMenuBar(uncapped ? allQuotaItems : statusBarQuotaMode.items)
        }
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .followMenuBar(uncapped ? allQuotaItems : statusBarQuotaMode.items)
        }

        let normalized = QuotaParser.accountKey(for: trimmed)
        let lookupKey = normalized.isEmpty ? trimmed.lowercased() : normalized
        let items = allQuotaItems
        if let matched = items.first(where: { $0.quota.accountKey == lookupKey })
            ?? items.first(where: { $0.quota.canonicalKey == lookupKey })
        {
            return .pinned(matched)
        }

        let displayName = providerDisplayName(forKey: trimmed)
        let hiddenSet = Set(displaySettings.hiddenProviderKeys)
        let matchingQuotas = quotas.filter { $0.canonicalKey == lookupKey }
        let allMatchingHidden = !matchingQuotas.isEmpty
            && matchingQuotas.allSatisfy { hiddenSet.contains($0.accountKey) }
        if hiddenSet.contains(lookupKey) || allMatchingHidden {
            return .pinnedHidden(canonicalKey: lookupKey, displayName: displayName)
        }
        return .pinnedAbsent(canonicalKey: lookupKey, displayName: displayName)
    }

    /// Returns the best human-readable provider label for `rawKey` using matching snapshot entries
    /// (including hidden or non-window providers) before falling back to account key formatting.
    func providerDisplayName(forKey rawKey: String) -> String {
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let normalized = QuotaParser.accountKey(for: trimmed)
        let lookupKey = normalized.isEmpty ? trimmed.lowercased() : normalized

        if let matched = quotas.first(where: { $0.accountKey == lookupKey })
            ?? quotas.first(where: { $0.canonicalKey == lookupKey })
        {
            let title = PersonalInfoRedaction.displayTitle(
                for: matched,
                in: quotas,
                hidePersonalInfo: displaySettings.hidePersonalInfo
            )
            let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedTitle.isEmpty {
                return title
            }
        }
        if displaySettings.hidePersonalInfo {
            let providerKey = QuotaParser.providerKey(fromAccountKey: lookupKey)
            if !providerKey.isEmpty {
                return QuotaParser.displayName(forProvider: providerKey)
            }
        }
        return Self.fallbackProviderDisplayName(for: trimmed)
    }

    /// Formats a readable fallback provider label when a pinned provider ID is absent from the snapshot.
    static func fallbackProviderDisplayName(for rawKey: String) -> String {
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let normalized = QuotaParser.accountKey(for: trimmed)
        let lookupKey = normalized.isEmpty ? trimmed.lowercased() : normalized
        let known = QuotaParser.displayName(forAccountKey: lookupKey)
        if known != lookupKey {
            return known
        }
        let words = lookupKey
            .split(whereSeparator: { $0 == "-" || $0 == "_" || $0 == " " })
            .map { segment -> String in
                guard let first = segment.first else { return "" }
                return first.uppercased() + segment.dropFirst()
            }
            .filter { !$0.isEmpty }
        return words.isEmpty ? trimmed : words.joined(separator: " ")
    }
}

/// Shareable descriptor backing `WidgetProviderEntity` so picker and fallback resolution
/// can be exercised directly from unit tests without importing WidgetKit/AppIntents.
public struct WidgetProviderOption: Equatable, Hashable, Sendable {
    public static let followMenuBarID = ""
    public static var followMenuBar: WidgetProviderOption {
        WidgetProviderOption(
            id: followMenuBarID,
            displayName: L("Follow Menu Bar")
        )
    }

    public let id: String
    public let displayName: String

    public init(id: String, displayName: String) {
        self.id = id
        self.displayName = displayName
    }
}

public enum WidgetProviderPickerResolver {
    public static func suggestedOptions(from snapshot: WidgetSnapshot?) -> [WidgetProviderOption] {
        var options: [WidgetProviderOption] = [.followMenuBar]
        guard let snapshot else { return options }
        var seen: Set<String> = [WidgetProviderOption.followMenuBarID]
        for item in snapshot.allQuotaItems {
            let key = item.quota.accountKey
            guard !key.isEmpty, seen.insert(key).inserted else { continue }
            let displayName = PersonalInfoRedaction.displayTitle(
                for: item.quota,
                in: snapshot.quotas,
                hidePersonalInfo: snapshot.displaySettings.hidePersonalInfo
            )
            options.append(WidgetProviderOption(id: key, displayName: displayName))
        }
        return options
    }

    public static func resolveOptions(
        for identifiers: [String],
        snapshot: WidgetSnapshot?
    ) -> [WidgetProviderOption] {
        let available = suggestedOptions(from: snapshot)
        let byID = Dictionary(uniqueKeysWithValues: available.map { ($0.id, $0) })
        return identifiers.map { identifier in
            if let match = byID[identifier] {
                return match
            }
            let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return .followMenuBar
            }
            let displayName = snapshot?.providerDisplayName(forKey: trimmed)
                ?? WidgetSnapshot.fallbackProviderDisplayName(for: trimmed)
            return WidgetProviderOption(id: identifier, displayName: displayName)
        }
    }
}
