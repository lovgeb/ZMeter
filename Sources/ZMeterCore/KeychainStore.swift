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
    public static let webhookAccountPrefix = "webhook-url."
    public static let itemAccessibility: CFString = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly

    /// Returns the Keychain account identifier for a Z.ai profile.
    /// Preserves `glmAccount` for the default profile and uses
    /// `z.ai-glm-api-key.<profileId>` for added profiles.
    public static func glmAccount(forProfileID profileID: String?) -> String {
        guard let profileID else { return glmAccount }
        let trimmed = profileID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return glmAccount }
        return "\(glmAccount).\(trimmed)"
    }

    public static func webhookURLAccount(for id: UUID) -> String {
        "\(webhookAccountPrefix)\(id.uuidString.lowercased())"
    }

    /// Deterministically maps a canonical or raw provider key to its Keychain account
    /// under `com.zmeter.menubar.provider-keys`, preserving `glmAccount` for Z.ai.
    public static func providerAccount(for rawProviderKey: String) -> String {
        let canonical = SubscriptionAttribution.canonicalKey(for: rawProviderKey)
        if canonical == "z.ai" {
            return glmAccount
        }
        let sanitized = sanitizeAccountComponent(canonical.isEmpty ? rawProviderKey : canonical)
        return "provider.\(sanitized).api-key"
    }

    /// Deterministically maps a local extension secret descriptor to its scoped Keychain
    /// account under `com.zmeter.menubar.provider-keys`.
    /// Uses `:` as a delimiter forbidden in sanitized components to prevent collisions.
    public static func extensionSecretAccount(extensionID: String, secretID: String) -> String {
        let extComponent = sanitizeAccountComponent(extensionID)
        let secretComponent = sanitizeAccountComponent(secretID)
        return "ext:\(extComponent):\(secretComponent)"
    }

    /// Returns the legacy dot-delimited Keychain account (`ext.<ext>.<secret>`) for read-only
    /// migration when neither sanitized component contains `.`, avoiding ambiguous collisions.
    public static func legacyExtensionSecretAccount(extensionID: String, secretID: String) -> String? {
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

    public let service: String
    private let operations: Operations

    public init(service: String = KeychainStore.defaultService) {
        self.service = service
        operations = .live
    }

    init(service: String = KeychainStore.defaultService, operations: Operations) {
        self.service = service
        self.operations = operations
    }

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

    public func readKey(account: String) -> String? {
        guard let data = readKeyData(account: account), let raw = String(data: data, encoding: .utf8) else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    @discardableResult
    public func saveKey(_ value: String, account: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else {
            return false
        }

        let match = matchQuery(account: account)
        let attributesToUpdate = updateAttributes(data: data)

        let updateStatus = operations.update(match, attributesToUpdate)
        if updateStatus == errSecSuccess {
            return true
        }
        if updateStatus == errSecItemNotFound {
            return operations.add(addQuery(account: account, data: data)) == errSecSuccess
        }
        if Self.attributeUpdateFallbackStatuses.contains(updateStatus) {
            return replaceItemWithNewAccessibility(account: account, matchQuery: match, data: data)
        }
        return false
    }

    @discardableResult
    public func deleteKey(account: String) -> Bool {
        let status = operations.delete(matchQuery(account: account))
        return status == errSecSuccess || status == errSecItemNotFound
    }

    private func readKeyData(account: String) -> Data? {
        let (status, item) = operations.copyMatching(readQuery(account: account))
        guard status == errSecSuccess, let data = item as? Data else {
            return nil
        }
        return data
    }

    private func replaceItemWithNewAccessibility(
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
