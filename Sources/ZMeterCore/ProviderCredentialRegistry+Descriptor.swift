import Foundation

/// Metadata describing how a built-in provider stores and resolves its API credential.
public struct ProviderCredentialDescriptor: Identifiable, Equatable, Sendable {
    public var id: String { canonicalKey }
    public let canonicalKey: String
    public let keychainAccount: String
    public let environmentVariables: [String]
    public let supportsLocalZCodeConfig: Bool
    public let supportsLocalGHCLI: Bool
    public let supportsLocalCursorState: Bool
    public let supportsLocalKiroState: Bool
    public let supportsLocalAmpSecrets: Bool
    public let supportsLocalIDEQuota: Bool

    public init(
        canonicalKey: String,
        keychainAccount: String,
        environmentVariables: [String],
        supportsLocalZCodeConfig: Bool = false,
        supportsLocalGHCLI: Bool = false,
        supportsLocalCursorState: Bool = false,
        supportsLocalKiroState: Bool = false,
        supportsLocalAmpSecrets: Bool = false,
        supportsLocalIDEQuota: Bool = false
    ) {
        self.canonicalKey = canonicalKey
        self.keychainAccount = keychainAccount
        self.environmentVariables = environmentVariables
        self.supportsLocalZCodeConfig = supportsLocalZCodeConfig
        self.supportsLocalGHCLI = supportsLocalGHCLI
        self.supportsLocalCursorState = supportsLocalCursorState
        self.supportsLocalKiroState = supportsLocalKiroState
        self.supportsLocalAmpSecrets = supportsLocalAmpSecrets
        self.supportsLocalIDEQuota = supportsLocalIDEQuota
    }

    public var sessionKeychainAccount: String {
        KeychainStore.providerSessionAccount(for: canonicalKey)
    }

    public func displayName(chinese: Bool = prefersChinese) -> String {
        if canonicalKey == "z.ai" {
            return L("Z.ai / Zhipu GLM", chinese: chinese)
        }
        if canonicalKey == "kiro" {
            return "Kiro"
        }
        if canonicalKey == "warp" {
            return "Warp"
        }
        return QuotaParser.displayName(forProvider: canonicalKey)
    }

    public func inputPlaceholder(chinese: Bool = prefersChinese) -> String {
        if canonicalKey == "z.ai" {
            return L("Enter GLM or Z.ai API key", chinese: chinese)
        }
        if canonicalKey == "warp" {
            return L("Enter Warp API key (wk-...)", chinese: chinese)
        }
        let providerName = displayName(chinese: chinese)
        return String(format: L("Enter %@ API key", chinese: chinese), providerName)
    }
}
