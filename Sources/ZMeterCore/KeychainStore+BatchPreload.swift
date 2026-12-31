import Foundation
import Security

public extension KeychainStore {
    /// Preloads all Keychain items for `service` in a single `SecItemCopyMatching` IPC call
    /// and records a service-wide snapshot expiry so both hits and missing accounts resolve
    /// from memory within `cacheTTL`.
    func preloadCache() {
        guard !isAccessDisabled(), cacheTTL > 0 else { return }
        let currentNow = now()
        let expectedGlobalGeneration: UInt64
        let expectedAccountGenerations: [String: UInt64]

        cacheLock.lock()
        if let snapshotExpiresAt, currentNow < snapshotExpiresAt {
            cacheLock.unlock()
            return
        }
        expectedGlobalGeneration = globalGeneration
        expectedAccountGenerations = accountGenerations
        cacheLock.unlock()

        let (status, item) = operations.copyMatching(preloadQuery())
        if status == errSecSuccess {
            guard let loadedValues = Self.decodePreloadedItems(from: item) else {
                return
            }
            storePreloadedSnapshot(
                loadedValues,
                expectedGlobalGeneration: expectedGlobalGeneration,
                expectedAccountGenerations: expectedAccountGenerations
            )
            return
        }
        if status == errSecItemNotFound {
            storePreloadedSnapshot(
                [:],
                expectedGlobalGeneration: expectedGlobalGeneration,
                expectedAccountGenerations: expectedAccountGenerations
            )
        }
    }
}

extension KeychainStore {
    func preloadQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll
        ]
    }

    static func decodePreloadedItems(from item: Any?) -> [String: String?]? {
        let entries: [[String: Any]]
        if let array = item as? [[String: Any]] {
            entries = array
        } else if let single = item as? [String: Any] {
            entries = [single]
        } else {
            return nil
        }

        var values: [String: String?] = [:]
        values.reserveCapacity(entries.count)
        for entry in entries {
            guard let account = entry[kSecAttrAccount as String] as? String, !account.isEmpty else {
                continue
            }
            let decoded = decodeKeyString(from: entry[kSecValueData as String])
            if values[account] == nil || decoded != nil {
                values[account] = decoded
            }
        }
        return values
    }

    private func storePreloadedSnapshot(
        _ loadedValues: [String: String?],
        expectedGlobalGeneration: UInt64,
        expectedAccountGenerations: [String: UInt64]
    ) {
        guard cacheTTL > 0 else { return }
        let expiresAt = now().addingTimeInterval(cacheTTL)
        cacheLock.lock()
        defer { cacheLock.unlock() }
        guard globalGeneration == expectedGlobalGeneration else { return }

        let excluded = Set(accountGenerations.compactMap { account, currentGeneration in
            currentGeneration != (expectedAccountGenerations[account] ?? 0) ? account : nil
        })

        for account in Array(cache.keys) where !excluded.contains(account) {
            if loadedValues[account] == nil {
                cache.removeValue(forKey: account)
            }
        }
        for (account, value) in loadedValues where !excluded.contains(account) {
            cache[account] = CacheEntry(value: value, expiresAt: expiresAt)
        }

        snapshotExpiresAt = expiresAt
        snapshotExcludedAccounts = excluded
    }

    func isCacheable(account _: String) -> Bool {
        cacheTTL > 0
    }

    func currentGenerationLocked(for account: String) -> CacheGeneration {
        CacheGeneration(global: globalGeneration, account: accountGenerations[account] ?? 0)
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
        if let snapshotExpiresAt {
            if currentNow < snapshotExpiresAt {
                if !snapshotExcludedAccounts.contains(account) {
                    return .hit(nil)
                }
            } else {
                self.snapshotExpiresAt = nil
                snapshotExcludedAccounts.removeAll()
            }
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
            snapshotExcludedAccounts.remove(account)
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
            snapshotExcludedAccounts.remove(account)
        } else {
            cache.removeValue(forKey: account)
            if snapshotExpiresAt != nil {
                snapshotExcludedAccounts.insert(account)
            }
        }
    }
}
