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
public final class KeychainStore: InteractionModeAPIKeyStoring {
    public static let shared = KeychainStore()
    public static let defaultService = "com.zmeter.menubar.provider-keys"
    public static let glmAccount = "z.ai-glm-api-key"
    public static let itemAccessibility: CFString = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    public static let defaultCacheTTL: TimeInterval = 900
    public static let defaultDenialCooldown: TimeInterval = 6 * 60 * 60

    static let denialCooldownStatuses: Set<OSStatus> = [
        errSecInteractionNotAllowed,
        errSecUserCanceled,
        errSecAuthFailed
    ]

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

    fileprivate struct CacheGeneration: Equatable {
        let global: UInt64
        let account: UInt64
    }

    fileprivate enum CacheLookup {
        case bypass
        case hit(String?)
        case miss(CacheGeneration)
    }

    public let service: String
    private let operations: Operations
    private let cacheTTL: TimeInterval
    private let denialCooldown: TimeInterval
    private let now: () -> Date
    private let isAccessDisabled: () -> Bool
    private let cacheLock = NSLock()
    private var cache: [String: CacheEntry] = [:]
    private var denialCooldowns: [String: Date] = [:]
    private var globalGeneration: UInt64 = 0
    private var accountGenerations: [String: UInt64] = [:]

    public init(
        service: String = KeychainStore.defaultService,
        cacheTTL: TimeInterval = KeychainStore.defaultCacheTTL,
        denialCooldown: TimeInterval = KeychainStore.defaultDenialCooldown,
        now: @escaping () -> Date = Date.init,
        isAccessDisabled: @escaping () -> Bool = { KeychainAccessPolicy.isDisabled() }
    ) {
        self.service = service
        operations = .live
        self.cacheTTL = cacheTTL
        self.denialCooldown = denialCooldown
        self.now = now
        self.isAccessDisabled = isAccessDisabled
    }

    init(
        service: String = KeychainStore.defaultService,
        operations: Operations,
        cacheTTL: TimeInterval = KeychainStore.defaultCacheTTL,
        denialCooldown: TimeInterval = KeychainStore.defaultDenialCooldown,
        now: @escaping () -> Date = Date.init,
        isAccessDisabled: @escaping () -> Bool = { KeychainAccessPolicy.isDisabled() }
    ) {
        self.service = service
        self.operations = operations
        self.cacheTTL = cacheTTL
        self.denialCooldown = denialCooldown
        self.now = now
        self.isAccessDisabled = isAccessDisabled
    }

    public func invalidateCache(account: String? = nil) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let account {
            accountGenerations[account, default: 0] &+= 1
            cache.removeValue(forKey: account)
            denialCooldowns.removeValue(forKey: account)
        } else {
            globalGeneration &+= 1
            cache.removeAll()
            denialCooldowns.removeAll()
        }
    }

    public func clearDenialCooldown(account: String? = nil) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let account {
            denialCooldowns.removeValue(forKey: account)
        } else {
            denialCooldowns.removeAll()
        }
    }

    public func isInDenialCooldown(account: String) -> Bool {
        let currentNow = now()
        cacheLock.lock()
        defer { cacheLock.unlock() }
        guard let expiresAt = denialCooldowns[account] else { return false }
        if currentNow < expiresAt {
            return true
        }
        denialCooldowns.removeValue(forKey: account)
        return false
    }

    public func readKey(account: String) -> String? {
        readKey(account: account, interactionMode: .interactive)
    }

    public func readKey(account: String, interactionMode: KeychainInteractionMode) -> String? {
        guard !isAccessDisabled(), !isInDenialCooldown(account: account) else { return nil }

        let expectedGeneration: CacheGeneration
        switch lookupCache(for: account) {
        case .bypass:
            expectedGeneration = snapshotGeneration(for: account)
        case let .hit(cached):
            return cached
        case let .miss(generation):
            expectedGeneration = generation
        }

        let query = readQuery(account: account, interactionMode: interactionMode)
        let (status, item) = operations.copyMatching(query)
        return handleReadResult(status: status, item: item, account: account, expectedGeneration: expectedGeneration)
    }

    @discardableResult
    public func saveKey(_ value: String, account: String) -> Bool {
        guard !isAccessDisabled() else { return false }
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
        guard !isAccessDisabled() else { return false }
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
}

private extension KeychainStore {
    func handleReadResult(
        status: OSStatus,
        item: Any?,
        account: String,
        expectedGeneration: CacheGeneration
    ) -> String? {
        if status == errSecSuccess {
            clearDenialCooldown(account: account)
            let resolved = Self.decodeKeyString(from: item)
            storeCachedValueIfUnchanged(resolved, for: account, expectedGeneration: expectedGeneration)
            return resolved
        }
        if status == errSecItemNotFound {
            clearDenialCooldown(account: account)
            storeCachedValueIfUnchanged(nil, for: account, expectedGeneration: expectedGeneration)
            return nil
        }
        if Self.denialCooldownStatuses.contains(status) {
            storeDenialCooldownIfUnchanged(for: account, expectedGeneration: expectedGeneration)
        }
        return nil
    }

    func isCacheable(account _: String) -> Bool {
        cacheTTL > 0
    }

    func currentGenerationLocked(for account: String) -> CacheGeneration {
        CacheGeneration(global: globalGeneration, account: accountGenerations[account] ?? 0)
    }

    func snapshotGeneration(for account: String) -> CacheGeneration {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return currentGenerationLocked(for: account)
    }

    func storeDenialCooldownIfUnchanged(
        for account: String,
        expectedGeneration: CacheGeneration
    ) {
        guard denialCooldown > 0 else { return }
        let expiresAt = now().addingTimeInterval(denialCooldown)
        cacheLock.lock()
        if currentGenerationLocked(for: account) == expectedGeneration {
            denialCooldowns[account] = expiresAt
        }
        cacheLock.unlock()
    }

    func lookupCache(for account: String) -> CacheLookup {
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

    func storeCachedValueIfUnchanged(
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

    func beginMutation(for account: String) -> CacheGeneration {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        accountGenerations[account, default: 0] &+= 1
        denialCooldowns.removeValue(forKey: account)
        return currentGenerationLocked(for: account)
    }

    func finishMutation(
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

    func readQuery(
        account: String,
        interactionMode: KeychainInteractionMode = .interactive
    ) -> [String: Any] {
        var query = matchQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        if interactionMode == .backgroundNonInteractive {
            query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        }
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
