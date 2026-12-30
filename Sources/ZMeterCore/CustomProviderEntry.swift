import Foundation

/// User-defined provider entry persisted in `QuotaDisplaySettings` (credentials live strictly in Keychain).
public struct CustomProviderEntry: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String { key }
    public let key: String
    public var displayName: String

    public init(key: String, displayName: String) {
        let trimmedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedKey = ProviderCatalog.normalizeProviderKey(key)
        self.key = normalizedKey.isEmpty ? ProviderCatalog.slugKey(for: trimmedName, existingKeys: []) : normalizedKey
        self.displayName = trimmedName.isEmpty ? self.key : trimmedName
    }

    public var sanitized: CustomProviderEntry? {
        let trimmedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedKey = ProviderCatalog.normalizeProviderKey(key)
        guard !normalizedKey.isEmpty, !trimmedName.isEmpty else { return nil }
        return CustomProviderEntry(key: normalizedKey, displayName: trimmedName)
    }
}
