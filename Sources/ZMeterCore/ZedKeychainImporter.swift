import Foundation
import Security

/// Typed errors emitted by the explicit user-initiated `Import from Zed` Keychain action.
public enum ZedKeychainImportError: Error, Equatable, Sendable {
    case keychainDisabled
    case notFound
    case userCanceled
    case saveFailed
    case keychainError(OSStatus)

    public func localizedMessage(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .keychainDisabled:
            return L("Keychain access is disabled.", chinese: chinese)
        case .notFound:
            return L("No Zed credential found in macOS Keychain.", chinese: chinese)
        case .userCanceled:
            return L("Keychain access was canceled.", chinese: chinese)
        case .saveFailed:
            return L("Failed to save imported Zed credential to Keychain.", chinese: chinese)
        case let .keychainError(status):
            return String(
                format: L("Could not read Zed credential from Keychain (status %d).", chinese: chinese),
                Int(status)
            )
        }
    }
}

/// Performs an explicit, user-initiated interactive read of Zed's macOS Keychain credential
/// and copies it into ZMeter's own Keychain slot so background refreshes remain non-interactive.
/// Never invoke this importer from background refresh paths.
public enum ZedKeychainImporter {
    public typealias QueryRunner = ([String: Any]) -> (OSStatus, Any?)

    static let candidateServices: [String] = [
        "https://cloud.zed.dev",
        "cloud.zed.dev",
        "zed-cloud",
        "dev.zed.Zed"
    ]

    public static let liveQueryRunner: QueryRunner = { query in
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        return (status, item)
    }

    /// Reads Zed's local Keychain credential interactively and stores it in ZMeter's Keychain account.
    public static func importFromZedKeychain(
        into keychain: APIKeyStoring,
        isKeychainDisabled: () -> Bool = { KeychainAccessPolicy.isDisabled() },
        queryRunner: QueryRunner = liveQueryRunner
    ) -> Result<String, ZedKeychainImportError> {
        guard !isKeychainDisabled() else {
            return .failure(.keychainDisabled)
        }

        let readResult = readZedCredential(queryRunner: queryRunner)
        switch readResult {
        case let .failure(error):
            return .failure(error)
        case let .success(token):
            let account = KeychainStore.providerAccount(for: "zed")
            ZMeterLogger.registerSensitiveValue(token, forKey: account)
            guard keychain.saveKey(token, account: account) else {
                return .failure(.saveFailed)
            }
            return .success(token)
        }
    }

    static func readZedCredential(
        queryRunner: QueryRunner = liveQueryRunner
    ) -> Result<String, ZedKeychainImportError> {
        var lastError: OSStatus?

        for service in candidateServices {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecReturnData as String: true,
                kSecReturnAttributes as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne
            ]
            let (status, item) = queryRunner(query)
            if status == errSecSuccess {
                if let token = extractCredential(from: item) {
                    ZMeterLogger.registerSensitiveValue(token, forKey: KeychainStore.providerAccount(for: "zed"))
                    return .success(token)
                }
                continue
            }
            if status == errSecUserCanceled || status == errSecAuthFailed {
                return .failure(.userCanceled)
            }
            if status != errSecItemNotFound {
                lastError = status
            }
        }

        let internetQuery: [String: Any] = [
            kSecClass as String: kSecClassInternetPassword,
            kSecAttrServer as String: "cloud.zed.dev",
            kSecReturnData as String: true,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        let (internetStatus, internetItem) = queryRunner(internetQuery)
        if internetStatus == errSecSuccess, let token = extractCredential(from: internetItem) {
            ZMeterLogger.registerSensitiveValue(token, forKey: KeychainStore.providerAccount(for: "zed"))
            return .success(token)
        }
        if internetStatus == errSecUserCanceled || internetStatus == errSecAuthFailed {
            return .failure(.userCanceled)
        }

        if let lastError {
            return .failure(.keychainError(lastError))
        }
        return .failure(.notFound)
    }

    static func extractCredential(from item: Any?) -> String? {
        if let data = item as? Data {
            return decodeTokenData(data, account: nil)
        }
        guard let attrs = item as? [String: Any],
              let data = attrs[kSecValueData as String] as? Data else { return nil }
        let account = (attrs[kSecAttrAccount as String] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return decodeTokenData(data, account: account)
    }

    private static func decodeTokenData(_ data: Data, account: String?) -> String? {
        guard let raw = String(bytes: data, encoding: .utf8) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for key in ["access_token", "accessToken", "token", "apiKey"] {
                if let value = json[key] as? String {
                    let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty {
                        return clean
                    }
                }
            }
        }

        if trimmed.contains(" ") {
            return trimmed
        }
        if let account, !account.isEmpty, account.allSatisfy(\.isNumber) {
            return "\(account) \(trimmed)"
        }
        return trimmed
    }
}

public extension TokscaleService {
    /// Explicitly imports Zed's macOS Keychain credential into ZMeter's Keychain slot
    /// on the credential queue. Must only be invoked by an explicit user action.
    func importZedCredentialFromKeychain(
        completion: @escaping (Result<APIKeyState, ZedKeychainImportError>) -> Void
    ) {
        credentialQueue.async { [self] in
            let result = ZedKeychainImporter.importFromZedKeychain(into: keychain)
            switch result {
            case .success:
                let state = APIKeyState(
                    source: currentAPIKeySource(forProvider: "zed", interactionMode: .backgroundNonInteractive),
                    hasKeychainKey: true
                )
                completion(.success(state))
            case let .failure(error):
                completion(.failure(error))
            }
        }
    }
}
