import Foundation

public enum CLIProviderCommandError: Error, LocalizedError, Equatable, Sendable {
    case unknownProvider(String)
    case emptyStdinKey(String)
    case keychainSaveFailed(provider: String, environmentVariables: [String])
    case keychainDeleteFailed(provider: String)
    case outputWriteFailed(String)

    public var errorDescription: String? {
        switch self {
        case let .unknownProvider(raw):
            let supported = ProviderCredentialRegistry.builtInProviders
                .map(\.canonicalKey)
                .joined(separator: ", ")
            return "Unknown provider '\(raw)'. Supported providers: \(supported)."
        case let .emptyStdinKey(provider):
            return "API key from stdin is empty. Pipe a non-empty key to "
                + "'zmeter config providers set-key \(provider) --stdin'."
        case let .keychainSaveFailed(provider, envVars):
            let envHint = envVars.isEmpty
                ? ""
                : " Alternatively, set one of: \(envVars.joined(separator: ", "))."
            return "Failed to save API key for '\(provider)' to macOS Keychain. "
                + "If running over SSH or in a headless session, unlock the login keychain with "
                + "'security unlock-keychain ~/Library/Keychains/login.keychain-db'.\(envHint)"
        case let .keychainDeleteFailed(provider):
            return "Failed to clear API key for '\(provider)' from macOS Keychain. "
                + "If running over SSH or in a headless session, unlock the login keychain with "
                + "'security unlock-keychain ~/Library/Keychains/login.keychain-db'."
        case let .outputWriteFailed(detail):
            return "Failed to write diagnostic output: \(detail)"
        }
    }
}

public struct CLIProviderInfo: Codable, Equatable, Sendable {
    public let key: String
    public let displayName: String
    public let enabled: Bool
    public let hidden: Bool
    public let credentialSource: String
    public let hasKeychainKey: Bool
    public let environmentVariables: [String]
    public let supportsLocalConfig: Bool

    public init(
        key: String,
        displayName: String,
        enabled: Bool,
        hidden: Bool,
        credentialSource: String,
        hasKeychainKey: Bool,
        environmentVariables: [String],
        supportsLocalConfig: Bool
    ) {
        self.key = key
        self.displayName = displayName
        self.enabled = enabled
        self.hidden = hidden
        self.credentialSource = credentialSource
        self.hasKeychainKey = hasKeychainKey
        self.environmentVariables = environmentVariables
        self.supportsLocalConfig = supportsLocalConfig
    }
}

public struct CLIProvidersListPayload: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let defaultsDomain: String?
    public let providers: [CLIProviderInfo]

    public init(
        schemaVersion: Int = CLIProvidersListPayload.currentSchemaVersion,
        defaultsDomain: String?,
        providers: [CLIProviderInfo]
    ) {
        self.schemaVersion = schemaVersion
        self.defaultsDomain = defaultsDomain
        self.providers = providers
    }
}

public struct CLIProviderMutationPayload: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let action: String
    public let provider: String
    public let displayName: String
    public let enabled: Bool
    public let hidden: Bool
    public let credentialSource: String
    public let hasKeychainKey: Bool
    public let defaultsDomain: String?

    public init(
        schemaVersion: Int = CLIProviderMutationPayload.currentSchemaVersion,
        action: String,
        provider: String,
        displayName: String,
        enabled: Bool,
        hidden: Bool,
        credentialSource: String,
        hasKeychainKey: Bool,
        defaultsDomain: String?
    ) {
        self.schemaVersion = schemaVersion
        self.action = action
        self.provider = provider
        self.displayName = displayName
        self.enabled = enabled
        self.hidden = hidden
        self.credentialSource = credentialSource
        self.hasKeychainKey = hasKeychainKey
        self.defaultsDomain = defaultsDomain
    }
}

public struct CLIConfigValidationCheck: Codable, Equatable, Sendable {
    public let name: String
    public let status: String
    public let message: String

    public init(name: String, status: String, message: String) {
        self.name = name
        self.status = status
        self.message = message
    }
}

public struct CLIConfigValidatePayload: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let valid: Bool
    public let defaultsDomain: String?
    public let checks: [CLIConfigValidationCheck]
    public let binaries: [CLIBinaryDiagnostic]
    public let providers: [CLIProviderInfo]

    public init(
        schemaVersion: Int = CLIConfigValidatePayload.currentSchemaVersion,
        valid: Bool,
        defaultsDomain: String?,
        checks: [CLIConfigValidationCheck],
        binaries: [CLIBinaryDiagnostic],
        providers: [CLIProviderInfo]
    ) {
        self.schemaVersion = schemaVersion
        self.valid = valid
        self.defaultsDomain = defaultsDomain
        self.checks = checks
        self.binaries = binaries
        self.providers = providers
    }
}

public extension CLIFormatter {
    static func formatProvidersListJSON(_ payload: CLIProvidersListPayload) throws -> String {
        try encodeRedactedCLIJSON(payload)
    }

    static func formatProvidersListText(_ payload: CLIProvidersListPayload) -> String {
        var lines = ["ZMeter Providers (\(payload.providers.count)):"]
        for item in payload.providers {
            let state = item.enabled ? "enabled" : "hidden"
            let keychain = item.hasKeychainKey ? "keychain:yes" : "keychain:no"
            let envText = item.environmentVariables.isEmpty
                ? "none"
                : item.environmentVariables.joined(separator: ",")
            lines.append(
                "  \(item.key) (\(item.displayName)): \(state) · "
                    + "source:\(item.credentialSource) · \(keychain) · env:\(envText)"
            )
        }
        return ZMeterLogger.redact(lines.joined(separator: "\n"))
    }

    static func formatProviderMutationJSON(_ payload: CLIProviderMutationPayload) throws -> String {
        try encodeRedactedCLIJSON(payload)
    }

    static func formatProviderMutationText(_ payload: CLIProviderMutationPayload) -> String {
        let message = switch payload.action {
        case "enable":
            "Enabled provider '\(payload.provider)' (\(payload.displayName))."
        case "disable":
            "Disabled provider '\(payload.provider)' (\(payload.displayName))."
        case "set-key":
            "Saved API key for '\(payload.provider)' (\(payload.displayName)) in macOS Keychain."
        case "clear-key":
            "Cleared Keychain API key for '\(payload.provider)' (\(payload.displayName)). "
                + "Active credential source: \(payload.credentialSource)."
        default:
            "Updated provider '\(payload.provider)' (\(payload.action))."
        }
        return ZMeterLogger.redact(message)
    }

    static func formatConfigValidateJSON(_ payload: CLIConfigValidatePayload) throws -> String {
        try encodeRedactedCLIJSON(payload)
    }

    static func formatConfigValidateText(_ payload: CLIConfigValidatePayload) -> String {
        let header = payload.valid ? "ZMeter Config Validation [ok]" : "ZMeter Config Validation [failed]"
        var lines = [header]
        for check in payload.checks {
            lines.append("  [\(check.status)] \(check.name): \(check.message)")
        }
        return ZMeterLogger.redact(lines.joined(separator: "\n"))
    }

    private static func encodeRedactedCLIJSON(_ value: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(value)
        let raw = String(bytes: data, encoding: .utf8) ?? ""
        return ZMeterLogger.redact(raw)
    }
}
