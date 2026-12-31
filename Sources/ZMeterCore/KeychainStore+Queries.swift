import Foundation
import LocalAuthentication
import Security

extension KeychainStore {
    static func nonInteractiveAuthContext() -> LAContext {
        let context = LAContext()
        context.interactionNotAllowed = true
        return context
    }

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
            query[kSecUseAuthenticationContext as String] = Self.nonInteractiveAuthContext()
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
