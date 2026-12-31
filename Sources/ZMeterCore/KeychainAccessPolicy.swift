import Foundation
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

/// Interaction policy for macOS Keychain queries.
public enum KeychainInteractionMode: Equatable, Sendable {
    /// Allows macOS Keychain authorization dialogs during explicit user-initiated actions.
    case interactive
    /// Passes a non-interactive `LAContext` via `kSecUseAuthenticationContext` so background refreshes never prompt.
    case backgroundNonInteractive
}

/// Optional refinement of `APIKeyStoring` for stores that support explicit interaction modes
/// and denial-cooldown invalidation.
public protocol InteractionModeAPIKeyStoring: APIKeyStoring {
    func readKey(account: String, interactionMode: KeychainInteractionMode) -> String?
    func clearDenialCooldown(account: String?)
}

/// Lightweight wrapper forwarding `APIKeyStoring` reads in `.backgroundNonInteractive` mode
/// so background pollers never trigger macOS Keychain UI prompts while keeping existing
/// `APIKeyStoring` consumers compiling unchanged.
public struct NonInteractiveKeychainStore: APIKeyStoring {
    private let base: APIKeyStoring

    public init(base: APIKeyStoring) {
        self.base = base
    }

    public func readKey(account: String) -> String? {
        if let modeAware = base as? InteractionModeAPIKeyStoring {
            return modeAware.readKey(account: account, interactionMode: .backgroundNonInteractive)
        }
        return base.readKey(account: account)
    }

    @discardableResult
    public func saveKey(_ value: String, account: String) -> Bool {
        base.saveKey(value, account: account)
    }

    @discardableResult
    public func deleteKey(account: String) -> Bool {
        base.deleteKey(account: account)
    }
}

public extension APIKeyStoring {
    /// Returns a view of this store that performs all Keychain reads in non-interactive background mode.
    var nonInteractive: APIKeyStoring {
        if self is NonInteractiveKeychainStore {
            return self
        }
        return NonInteractiveKeychainStore(base: self)
    }

    /// Clears any active authorization-denial cooldown for the specified account (or all accounts when `nil`).
    func clearDenialCooldown(account: String? = nil) {
        (self as? InteractionModeAPIKeyStoring)?.clearDenialCooldown(account: account)
    }
}

/// Process-wide Keychain opt-out policy combining `QuotaDisplaySettings.disableKeychainAccess`
/// with the `ZMETER_DISABLE_KEYCHAIN_ACCESS` environment override (`1`, `true`, `yes`).
public enum KeychainAccessPolicy {
    public static let environmentVariable = "ZMETER_DISABLE_KEYCHAIN_ACCESS"

    private static let lock = NSLock()
    private static var userDisabledPreference = false

    public static func parseEnvironmentFlag(_ rawValue: String?) -> Bool {
        guard let rawValue else { return false }
        switch rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "1", "true", "yes":
            return true
        default:
            return false
        }
    }

    public static var hasEnvironmentOverride: Bool {
        let raw = getenv(environmentVariable).map { String(cString: $0) }
        return parseEnvironmentFlag(raw)
    }

    public static func hasEnvironmentOverride(in environment: [String: String]) -> Bool {
        parseEnvironmentFlag(environment[environmentVariable])
    }

    public static var userPreferenceDisabled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return userDisabledPreference
    }

    public static func setUserPreferenceDisabled(_ disabled: Bool) {
        lock.lock()
        userDisabledPreference = disabled
        lock.unlock()
    }

    public static func isDisabled(environment: [String: String]? = nil) -> Bool {
        if let environment {
            if hasEnvironmentOverride(in: environment) {
                return true
            }
        } else if hasEnvironmentOverride {
            return true
        }
        return userPreferenceDisabled
    }
}
