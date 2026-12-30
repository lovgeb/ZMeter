import Foundation
import Security

/// Abstraction over macOS Keychain storage for provider API keys so tests can
/// substitute an in-memory store without touching the login keychain.
public protocol APIKeyStoring {
    func readKey(account: String) -> String?
    @discardableResult func saveKey(_ value: String, account: String) -> Bool
    @discardableResult func deleteKey(account: String) -> Bool
}

/// Native macOS Keychain helper backed by the Security framework.
/// Never writes secrets to UserDefaults, plaintext files, or debug logs.
public final class KeychainStore: APIKeyStoring {
    public static let shared = KeychainStore()
    public static let defaultService = "com.zmeter.menubar.provider-keys"
    public static let glmAccount = "z.ai-glm-api-key"
    public static let itemAccessibility: CFString = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    public static let defaultCacheTTL: TimeInterval = 900

    static let attributeUpdateFallbackStatuses: Set<OSStatus> = [
        errSecParam,
        errSecUnimplemented,
        errSecNotAvailable,
        errSecReadOnlyAttr,
        errSecNoSuchAttr
    ]

    struct Operations {
        let copyMatching: ([String: Any]) -> (OSStatus, Any?)
        let update: ([String: Any], [String: Any]) -> OSStatus
        let add: ([String: Any]) -> OSStatus
        let delete: ([String: Any]) -> OSStatus

        static let live = Operations(
            copyMatching: { query in
                var item: CFTypeRef?
                let status = SecItemCopyMatching(query as CFDictionary, &item)
                return (status, item)
            },
            update: { query, attributes in
                SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            },
            add: { query in
                SecItemAdd(query as CFDictionary, nil)
            },
            delete: { query in
                SecItemDelete(query as CFDictionary)
            }
        )
    }

    private struct CacheEntry {
        let value: String?
        let expiresAt: Date
    }

    private struct CacheGeneration: Equatable {
        let global: UInt64
        let account: UInt64
    }

    private enum CacheLookup {
        case bypass
        case hit(String?)
        case miss(CacheGeneration)
    }

    public let service: String
    private let operations: Operations
    private let cacheTTL: TimeInterval
    private let now: () -> Date
    private let cacheLock = NSLock()
    private var cache: [String: CacheEntry] = [:]
    private var globalGeneration: UInt64 = 0
    private var accountGenerations: [String: UInt64] = [:]

    public init(
        service: String = KeychainStore.defaultService,
        cacheTTL: TimeInterval = KeychainStore.defaultCacheTTL,
        now: @escaping () -> Date = Date.init
    ) {
        self.service = service
        operations = .live
        self.cacheTTL = cacheTTL
        self.now = now
    }

    init(
        service: String = KeychainStore.defaultService,
        operations: Operations,
        cacheTTL: TimeInterval = KeychainStore.defaultCacheTTL,
        now: @escaping () -> Date = Date.init
    ) {
        self.service = service
        self.operations = operations
        self.cacheTTL = cacheTTL
        self.now = now
    }

    public func invalidateCache(account: String? = nil) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let account {
            accountGenerations[account, default: 0] &+= 1
            cache.removeValue(forKey: account)
        } else {
            globalGeneration &+= 1
            cache.removeAll()
        }
    }

    public func readKey(account: String) -> String? {
        let expectedGeneration: CacheGeneration?
        switch lookupCache(for: account) {
        case .bypass:
            expectedGeneration = nil
        case let .hit(cached):
            return cached
        case let .miss(generation):
            expectedGeneration = generation
        }

        let (status, item) = operations.copyMatching(readQuery(account: account))
        if status == errSecSuccess {
            let resolved = Self.decodeKeyString(from: item)
            if let expectedGeneration {
                storeCachedValueIfUnchanged(resolved, for: account, expectedGeneration: expectedGeneration)
            }
            return resolved
        }
        if status == errSecItemNotFound {
            if let expectedGeneration {
                storeCachedValueIfUnchanged(nil, for: account, expectedGeneration: expectedGeneration)
            }
            return nil
        }
        return nil
    }

    @discardableResult
    public func saveKey(_ value: String, account: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else {
            return false
        }

        let mutationGeneration = beginMutation(for: account)
        let match = matchQuery(account: account)
        let attributesToUpdate = updateAttributes(data: data)

        let updateStatus = operations.update(match, attributesToUpdate)
        let saved: Bool = if updateStatus == errSecSuccess {
            true
        } else if updateStatus == errSecItemNotFound {
            operations.add(addQuery(account: account, data: data)) == errSecSuccess
        } else if Self.attributeUpdateFallbackStatuses.contains(updateStatus) {
            replaceItemWithNewAccessibility(account: account, matchQuery: match, data: data)
        } else {
            false
        }

        finishMutation(
            for: account,
            expectedGeneration: mutationGeneration,
            cachedValue: saved ? .some(trimmed) : nil
        )
        return saved
    }

    @discardableResult
    public func deleteKey(account: String) -> Bool {
        let mutationGeneration = beginMutation(for: account)
        let status = operations.delete(matchQuery(account: account))
        let deleted = status == errSecSuccess || status == errSecItemNotFound
        finishMutation(
            for: account,
            expectedGeneration: mutationGeneration,
            cachedValue: deleted ? .some(nil) : nil
        )
        return deleted
    }

    private func isCacheable(account _: String) -> Bool {
        cacheTTL > 0
    }

    private func currentGenerationLocked(for account: String) -> CacheGeneration {
        CacheGeneration(global: globalGeneration, account: accountGenerations[account] ?? 0)
    }

    private func lookupCache(for account: String) -> CacheLookup {
        guard isCacheable(account: account) else { return .bypass }
        let currentNow = now()
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let entry = cache[account] {
            if currentNow < entry.expiresAt {
                return .hit(entry.value)
            }
            cache.removeValue(forKey: account)
        }
        return .miss(currentGenerationLocked(for: account))
    }

    private func storeCachedValueIfUnchanged(
        _ value: String?,
        for account: String,
        expectedGeneration: CacheGeneration
    ) {
        guard isCacheable(account: account) else { return }
        let expiresAt = now().addingTimeInterval(cacheTTL)
        cacheLock.lock()
        if currentGenerationLocked(for: account) == expectedGeneration {
            cache[account] = CacheEntry(value: value, expiresAt: expiresAt)
        }
        cacheLock.unlock()
    }

    private func beginMutation(for account: String) -> CacheGeneration {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        accountGenerations[account, default: 0] &+= 1
        return currentGenerationLocked(for: account)
    }

    private func finishMutation(
        for account: String,
        expectedGeneration: CacheGeneration,
        cachedValue: String??
    ) {
        let expiresAt = now().addingTimeInterval(cacheTTL)
        cacheLock.lock()
        defer { cacheLock.unlock() }
        let isUncontended = currentGenerationLocked(for: account) == expectedGeneration
        accountGenerations[account, default: 0] &+= 1
        if isUncontended, isCacheable(account: account), let value = cachedValue {
            cache[account] = CacheEntry(value: value, expiresAt: expiresAt)
        } else {
            cache.removeValue(forKey: account)
        }
    }
}

extension KeychainStore {
    func matchQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    func readQuery(account: String) -> [String: Any] {
        var query = matchQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        return query
    }

    func updateAttributes(data: Data) -> [String: Any] {
        [
            kSecValueData as String: data,
            kSecAttrAccessible as String: Self.itemAccessibility
        ]
    }

    func addQuery(account: String, data: Data) -> [String: Any] {
        var query = matchQuery(account: account)
        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] = Self.itemAccessibility
        return query
    }

    static func decodeKeyString(from item: Any?) -> String? {
        guard let data = item as? Data, let raw = String(bytes: data, encoding: .utf8) else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    func readKeyData(account: String) -> Data? {
        let (status, item) = operations.copyMatching(readQuery(account: account))
        guard status == errSecSuccess, let data = item as? Data else {
            return nil
        }
        return data
    }

    func replaceItemWithNewAccessibility(
        account: String,
        matchQuery: [String: Any],
        data: Data
    ) -> Bool {
        let previousData = readKeyData(account: account)
        let deleteStatus = operations.delete(matchQuery)
        guard deleteStatus == errSecSuccess || deleteStatus == errSecItemNotFound else {
            return false
        }
        if operations.add(addQuery(account: account, data: data)) == errSecSuccess {
            return true
        }
        if let previousData {
            var restoreQuery = matchQuery
            restoreQuery[kSecValueData as String] = previousData
            _ = operations.add(restoreQuery)
        }
        return false
    }
}

public extension KeychainStore {
    /// Returns the Keychain account identifier for a Z.ai profile.
    /// Preserves `glmAccount` for the default profile and uses
    /// `z.ai-glm-api-key.<profileId>` for added profiles.
    static func glmAccount(forProfileID profileID: String?) -> String {
        guard let profileID else { return glmAccount }
        let trimmed = profileID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return glmAccount }
        return "\(glmAccount).\(trimmed)"
    }

    /// Deterministically maps a canonical or raw provider key to its Keychain account
    /// under `com.zmeter.menubar.provider-keys`, preserving `glmAccount` for Z.ai.
    static func providerAccount(for rawProviderKey: String) -> String {
        let canonical = SubscriptionAttribution.canonicalKey(for: rawProviderKey)
        if canonical == "z.ai" {
            return glmAccount
        }
        let sanitized = sanitizeAccountComponent(canonical.isEmpty ? rawProviderKey : canonical)
        return "provider.\(sanitized).api-key"
    }

    /// Deterministically maps a canonical or raw provider key to its scoped Keychain account
    /// for manual web session keys / Cookie headers under `com.zmeter.menubar.provider-keys`.
    static func providerSessionAccount(for rawProviderKey: String) -> String {
        let canonical = SubscriptionAttribution.canonicalKey(for: rawProviderKey)
        let sanitized = sanitizeAccountComponent(canonical.isEmpty ? rawProviderKey : canonical)
        return "provider.\(sanitized).session-key"
    }

    /// Deterministically maps a canonical or raw provider key to its scoped Keychain account
    /// for system-browser OAuth token payloads under `com.zmeter.menubar.provider-keys`.
    static func providerOAuthAccount(for rawProviderKey: String) -> String {
        let canonical = SubscriptionAttribution.canonicalKey(for: rawProviderKey)
        let sanitized = sanitizeAccountComponent(canonical.isEmpty ? rawProviderKey : canonical)
        return "provider.\(sanitized).oauth-token"
    }

    /// Deterministically maps a local extension secret descriptor to its scoped Keychain
    /// account under `com.zmeter.menubar.provider-keys`.
    /// Uses `:` as a delimiter forbidden in sanitized components to prevent collisions.
    static func extensionSecretAccount(extensionID: String, secretID: String) -> String {
        let extComponent = sanitizeAccountComponent(extensionID)
        let secretComponent = sanitizeAccountComponent(secretID)
        return "ext:\(extComponent):\(secretComponent)"
    }

    /// Returns the legacy dot-delimited Keychain account (`ext.<ext>.<secret>`) for read-only
    /// migration when neither sanitized component contains `.`, avoiding ambiguous collisions.
    static func legacyExtensionSecretAccount(extensionID: String, secretID: String) -> String? {
        let extComponent = sanitizeAccountComponent(extensionID)
        let secretComponent = sanitizeAccountComponent(secretID)
        guard !extComponent.contains("."), !secretComponent.contains(".") else {
            return nil
        }
        return "ext.\(extComponent).\(secretComponent)"
    }

    private static func sanitizeAccountComponent(_ raw: String) -> String {
        let lowered = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var scalars: [UnicodeScalar] = []
        scalars.reserveCapacity(lowered.unicodeScalars.count)
        for scalar in lowered.unicodeScalars {
            let value = scalar.value
            let isAlphaNum = (0x30 ... 0x39).contains(value) || (0x61 ... 0x7A).contains(value)
            let isAllowedPunct = value == 0x2D || value == 0x2E || value == 0x5F
            scalars.append(isAlphaNum || isAllowedPunct ? scalar : UnicodeScalar(0x5F))
        }
        let result = String(String.UnicodeScalarView(scalars))
        return result.isEmpty ? "unknown" : result
    }
}
