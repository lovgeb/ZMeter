import Foundation
import ZMeterCore

/// Serializes all webhook Keychain reads, writes, and deletes on a dedicated
/// background queue so `@MainActor` UI and alert paths never block on `securityd` IPC.
/// Does not retain a long-lived in-memory cache of plaintext webhook URLs.
final class WebhookCredentialCoordinator: @unchecked Sendable {
    private let queue: DispatchQueue
    private let keychain: APIKeyStoring

    init(
        keychain: APIKeyStoring = KeychainStore.shared,
        queue: DispatchQueue = DispatchQueue(label: "zmeter.webhook.credentials", qos: .utility)
    ) {
        self.keychain = keychain
        self.queue = queue
    }

    func probeConfiguredIDs(
        for destinations: [WebhookDestination],
        completion: @escaping (Set<UUID>) -> Void
    ) {
        queue.async { [keychain] in
            var configured = Set<UUID>()
            for destination in destinations {
                let account = destination.keychainAccount
                if let saved = keychain.readKey(account: account), !saved.isEmpty {
                    ZMeterLogger.registerSensitiveValue(saved, forKey: account)
                    configured.insert(destination.id)
                }
            }
            completion(configured)
        }
    }

    func saveURL(_ urlString: String, account: String) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [keychain] in
                let saved = keychain.saveKey(urlString, account: account)
                if saved {
                    ZMeterLogger.registerSensitiveValue(urlString, forKey: account)
                }
                continuation.resume(returning: saved)
            }
        }
    }

    @discardableResult
    func deleteURL(account: String) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [keychain] in
                let deleted = keychain.deleteKey(account: account)
                ZMeterLogger.registerSensitiveValue(nil, forKey: account)
                continuation.resume(returning: deleted)
            }
        }
    }

    func readValidatedURL(account: String) async -> Result<URL, WebhookURLValidationError> {
        await withCheckedContinuation { continuation in
            queue.async { [keychain] in
                guard let stored = keychain.readKey(account: account) else {
                    continuation.resume(returning: .failure(.empty))
                    return
                }
                let result = WebhookURLValidator.validate(stored).map { validatedURL in
                    ZMeterLogger.registerSensitiveValue(stored, forKey: account)
                    return validatedURL
                }
                continuation.resume(returning: result)
            }
        }
    }

    func readValidatedURLs(for destinations: [WebhookDestination]) async -> [UUID: URL] {
        guard !destinations.isEmpty else { return [:] }
        return await withCheckedContinuation { continuation in
            queue.async { [keychain] in
                var seenIDs = Set<UUID>()
                var resolved: [UUID: URL] = [:]
                for destination in destinations {
                    guard seenIDs.insert(destination.id).inserted else { continue }
                    let account = destination.keychainAccount
                    guard let stored = keychain.readKey(account: account),
                          case let .success(url) = WebhookURLValidator.validate(stored) else { continue }
                    ZMeterLogger.registerSensitiveValue(stored, forKey: account)
                    resolved[destination.id] = url
                }
                continuation.resume(returning: resolved)
            }
        }
    }
}
