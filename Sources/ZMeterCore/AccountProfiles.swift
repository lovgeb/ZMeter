import Foundation

/// Credential source backing a named ZMeter account profile.
/// Never stores raw API keys, tokens, or OAuth secrets — only environment/folder
/// pointers or a macOS Keychain account slot identifier.
public enum AccountProfileCredentialSource: Codable, Equatable, Hashable, Sendable {
    case defaultEnvironment
    case configDirectoryPath(String)
    case keychainSlot(String)

    private enum Kind: String, Codable {
        case defaultEnvironment
        case configDirectoryPath
        case keychainSlot
    }

    private enum CodingKeys: String, CodingKey {
        case kind
        case directoryPath = "path"
        case slot
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(Kind.self, forKey: .kind)
        switch kind {
        case .defaultEnvironment:
            self = .defaultEnvironment
        case .configDirectoryPath:
            let path = try container.decode(String.self, forKey: .directoryPath)
            self = .configDirectoryPath(path)
        case .keychainSlot:
            let slot = try container.decode(String.self, forKey: .slot)
            self = .keychainSlot(slot)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .defaultEnvironment:
            try container.encode(Kind.defaultEnvironment, forKey: .kind)
        case let .configDirectoryPath(path):
            try container.encode(Kind.configDirectoryPath, forKey: .kind)
            try container.encode(path, forKey: .directoryPath)
        case let .keychainSlot(slot):
            try container.encode(Kind.keychainSlot, forKey: .kind)
            try container.encode(slot, forKey: .slot)
        }
    }

    public var isDefaultEnvironment: Bool {
        if case .defaultEnvironment = self {
            return true
        }
        return false
    }

    public var configDirectoryPath: String? {
        if case let .configDirectoryPath(path) = self {
            let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return nil
    }

    public var keychainAccount: String? {
        if case let .keychainSlot(slot) = self {
            let trimmed = slot.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return nil
    }
}

/// Persistent named account profile for monitoring multiple accounts of the same provider
/// side by side via `CLAUDE_CONFIG_DIR`, `CODEX_HOME`, or per-profile Keychain slots.
public struct AccountProfile: Codable, Identifiable, Equatable, Hashable, Sendable {
    public static let supportedProviderKeys: [String] = ["claude", "codex", "z.ai"]

    public let id: String
    public let providerKey: String
    public var label: String
    public var isPaused: Bool
    public var credentialSource: AccountProfileCredentialSource

    public init(
        id: String = UUID().uuidString.lowercased(),
        providerKey: String,
        label: String,
        isPaused: Bool = false,
        credentialSource: AccountProfileCredentialSource
    ) {
        self.id = Self.sanitizedProfileID(id)
        self.providerKey = QuotaParser.canonicalKey(for: providerKey)
        self.label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        self.isPaused = isPaused
        self.credentialSource = Self.sanitizedCredentialSource(credentialSource)
    }

    public var accountKey: String {
        if credentialSource.isDefaultEnvironment {
            return providerKey
        }
        return QuotaParser.accountKey(providerKey: providerKey, profileID: id)
    }

    public var displayTitle: String {
        let baseName = QuotaParser.displayName(forProvider: providerKey)
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? baseName : "\(baseName) (\(trimmed))"
    }

    public static func supportsConfigDirectory(for providerKey: String) -> Bool {
        configEnvironmentVariable(for: providerKey) != nil
    }

    public static func supportsKeychainSlot(for providerKey: String) -> Bool {
        QuotaParser.canonicalKey(for: providerKey) == "z.ai"
    }

    public static func configEnvironmentVariable(for providerKey: String) -> String? {
        switch QuotaParser.canonicalKey(for: providerKey) {
        case "claude":
            "CLAUDE_CONFIG_DIR"
        case "codex":
            "CODEX_HOME"
        default:
            nil
        }
    }

    public static func configFolderLabel(for providerKey: String, chinese: Bool = prefersChinese) -> String {
        switch QuotaParser.canonicalKey(for: providerKey) {
        case "claude":
            L("Claude config folder", chinese: chinese)
        case "codex":
            L("Codex config folder", chinese: chinese)
        default:
            L("Config folder", chinese: chinese)
        }
    }

    public static func sanitizedProfileID(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = trimmed
            .replacingOccurrences(of: ":", with: "-")
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: "-")
        return cleaned.isEmpty ? UUID().uuidString.lowercased() : cleaned
    }

    public static func sanitized(_ profile: AccountProfile) -> AccountProfile? {
        let canonical = QuotaParser.canonicalKey(for: profile.providerKey)
        guard !canonical.isEmpty else { return nil }
        let cleanID = sanitizedProfileID(profile.id)
        let cleanLabel = profile.label.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSource = sanitizedCredentialSource(profile.credentialSource)
        return AccountProfile(
            id: cleanID,
            providerKey: canonical,
            label: cleanLabel.isEmpty ? QuotaParser.displayName(forProvider: canonical) : cleanLabel,
            isPaused: profile.isPaused,
            credentialSource: cleanSource
        )
    }

    private static func sanitizedCredentialSource(
        _ source: AccountProfileCredentialSource
    ) -> AccountProfileCredentialSource {
        switch source {
        case .defaultEnvironment:
            .defaultEnvironment
        case let .configDirectoryPath(path):
            .configDirectoryPath(path.trimmingCharacters(in: .whitespacesAndNewlines))
        case let .keychainSlot(slot):
            .keychainSlot(slot.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}

public enum AccountProfilePersistence {
    public static let defaultsKey = "accountProfiles.v1"

    public static func load(from defaults: UserDefaults = ZMeterDefaults.shared) -> [AccountProfile] {
        guard let data = defaults.data(forKey: defaultsKey), let decoded = try? JSONDecoder().decode(
            [AccountProfile].self,
            from: data
        ) else { return [] }
        return sanitize(decoded)
    }

    public static func save(_ profiles: [AccountProfile], to defaults: UserDefaults = ZMeterDefaults.shared) {
        let cleaned = sanitize(profiles)
        guard let data = try? JSONEncoder().encode(cleaned) else { return }
        defaults.set(data, forKey: defaultsKey)
    }

    public static func sanitize(_ profiles: [AccountProfile]) -> [AccountProfile] {
        var seenIDs = Set<String>()
        var seenAccountKeys = Set<String>()
        var result: [AccountProfile] = []
        for raw in profiles {
            guard let clean = AccountProfile.sanitized(raw), seenIDs.insert(clean.id).inserted,
                  seenAccountKeys.insert(clean.accountKey).inserted else { continue }
            result.append(clean)
        }
        return result
    }
}

public enum AccountProfileQuotaError: Error, Equatable, Sendable {
    case missingConfigFolder(providerKey: String)
    case configFolderNotFound(providerKey: String)
    case configFolderUnreadable(providerKey: String)
    case missingAPIKey

    public func localizedDescription(chinese: Bool) -> String {
        switch self {
        case let .missingConfigFolder(providerKey):
            let name = QuotaParser.displayName(forProvider: providerKey)
            return String(
                format: L("No config folder selected — choose a valid %@ folder.", chinese: chinese),
                name
            )
        case let .configFolderNotFound(providerKey):
            let name = QuotaParser.displayName(forProvider: providerKey)
            return String(
                format: L("Config folder not found — choose a valid %@ folder.", chinese: chinese),
                name
            )
        case let .configFolderUnreadable(providerKey):
            let name = QuotaParser.displayName(forProvider: providerKey)
            return String(
                format: L("Config folder cannot be read — check permissions for your %@ folder.", chinese: chinese),
                name
            )
        case .missingAPIKey:
            return L("No API key saved in Keychain", chinese: chinese)
        }
    }
}

extension AccountProfileQuotaError: LocalizedError {
    public var errorDescription: String? {
        localizedDescription(chinese: prefersChinese)
    }
}
