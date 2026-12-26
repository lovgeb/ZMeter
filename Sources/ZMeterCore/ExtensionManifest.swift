import Foundation

/// Declares a Keychain-backed secret injected into a local extension process as a `ZMETER_*` env var.
public struct ExtensionSecretDescriptor: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let label: String
    public let envVar: String?
    public let required: Bool

    private enum CodingKeys: String, CodingKey {
        case id
        case label
        case envVar
        case required
    }

    public init(id: String, label: String? = nil, envVar: String? = nil, required: Bool = false) {
        self.id = id
        self.label = (label?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? (label ?? id)
            : id
        self.envVar = envVar
        self.required = required
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedID = try container.decode(String.self, forKey: .id)
        let decodedLabel = try container.decodeIfPresent(String.self, forKey: .label)
        let trimmedLabel = decodedLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
        id = decodedID
        label = (trimmedLabel?.isEmpty == false) ? (trimmedLabel ?? decodedID) : decodedID
        envVar = try container.decodeIfPresent(String.self, forKey: .envVar)
        required = try container.decodeIfPresent(Bool.self, forKey: .required) ?? false
    }

    public var resolvedEnvVar: String {
        if let explicit = envVar?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            return explicit
        }
        return Self.derivedEnvVar(for: id)
    }

    public static func derivedEnvVar(for secretID: String) -> String {
        let upper = secretID.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        var scalars: [UnicodeScalar] = []
        scalars.reserveCapacity(upper.unicodeScalars.count)
        for scalar in upper.unicodeScalars {
            let value = scalar.value
            let isAlphaNum = (0x30 ... 0x39).contains(value) || (0x41 ... 0x5A).contains(value)
            scalars.append(isAlphaNum ? scalar : UnicodeScalar(0x5F))
        }
        let body = String(String.UnicodeScalarView(scalars))
        return body.hasPrefix("ZMETER_") ? body : "ZMETER_\(body)"
    }
}

/// Versioned manifest contract for a local quota extension under `~/.config/zmeter/extensions/<id>/manifest.json`.
public struct ExtensionManifest: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let id: String
    public let name: String
    public let command: [String]
    public let timeoutSeconds: TimeInterval?
    public let secrets: [ExtensionSecretDescriptor]

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case id
        case name
        case command
        case timeoutSeconds
        case secrets
    }

    public init(
        schemaVersion: Int = ExtensionManifest.currentSchemaVersion,
        id: String,
        name: String,
        command: [String],
        timeoutSeconds: TimeInterval? = nil,
        secrets: [ExtensionSecretDescriptor] = []
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.name = name
        self.command = command
        self.timeoutSeconds = timeoutSeconds
        self.secrets = secrets
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion)
            ?? Self.currentSchemaVersion
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        if let arrayCommand = try? container.decode([String].self, forKey: .command) {
            command = arrayCommand
        } else {
            let singleCommand = try container.decode(String.self, forKey: .command)
            command = singleCommand.isEmpty ? [] : [singleCommand]
        }
        timeoutSeconds = try container.decodeIfPresent(TimeInterval.self, forKey: .timeoutSeconds)
        secrets = try container.decodeIfPresent([ExtensionSecretDescriptor].self, forKey: .secrets) ?? []
    }

    public var effectiveTimeoutSeconds: TimeInterval {
        guard let requested = timeoutSeconds, requested.isFinite, requested > 0 else {
            return LocalExtensionHost.defaultTimeoutSeconds
        }
        return min(max(requested, 1), LocalExtensionHost.maxTimeoutSeconds)
    }
}

public enum ExtensionValidationError: Error, LocalizedError, Equatable, Sendable {
    case unsupportedSchemaVersion(Int)
    case invalidIdentifier(String)
    case directoryNameMismatch(expected: String, actual: String)
    case duplicateIdentifier(String)
    case emptyName
    case emptyCommand
    case invalidTimeout
    case invalidSecretDescriptor(String)
    case duplicateSecretID(String)
    case invalidSecretEnvVar(String)
    case manifestEscapesDirectory
    case executableEscapesDirectory
    case executableNotFound
    case executableNotRunnable
    case manifestTooLarge
    case malformedManifest(String)

    public var errorDescription: String? {
        switch self {
        case let .unsupportedSchemaVersion(version):
            "Unsupported extension schemaVersion \(version)"
        case let .invalidIdentifier(identifier):
            "Invalid extension identifier '\(identifier)'"
        case let .directoryNameMismatch(expected, actual):
            "Extension manifest id '\(actual)' must match directory name '\(expected)'"
        case let .duplicateIdentifier(identifier):
            "Duplicate extension identifier '\(identifier)'"
        case .emptyName:
            "Extension manifest name cannot be empty"
        case .emptyCommand:
            "Extension manifest command cannot be empty"
        case .invalidTimeout:
            "Extension manifest timeoutSeconds must be a positive number"
        case let .invalidSecretDescriptor(secretID):
            "Invalid extension secret identifier '\(secretID)'"
        case let .duplicateSecretID(secretID):
            "Duplicate extension secret identifier '\(secretID)'"
        case let .invalidSecretEnvVar(envVar):
            "Extension secret envVar '\(envVar)' must match ZMETER_[A-Z0-9_]+"
        case .manifestEscapesDirectory:
            "Extension manifest path escapes its extension directory"
        case .executableEscapesDirectory:
            "Extension executable path escapes its extension directory"
        case .executableNotFound:
            "Extension executable file not found"
        case .executableNotRunnable:
            "Extension executable lacks execute permissions"
        case .manifestTooLarge:
            "Extension manifest exceeds size limit"
        case let .malformedManifest(detail):
            "Malformed extension manifest: \(detail)"
        }
    }
}

/// Snapshot of a local extension discovered under `~/.config/zmeter/extensions/`.
public struct DiscoveredExtension: Identifiable, Equatable, Sendable {
    public let id: String
    public let directoryURL: URL
    public let manifest: ExtensionManifest?
    public let executablePath: String?
    public let arguments: [String]
    public let validationError: String?
    public let isEnabled: Bool

    public init(
        id: String,
        directoryURL: URL,
        manifest: ExtensionManifest?,
        executablePath: String?,
        arguments: [String],
        validationError: String?,
        isEnabled: Bool
    ) {
        self.id = id
        self.directoryURL = directoryURL
        self.manifest = manifest
        self.executablePath = executablePath
        self.arguments = arguments
        self.validationError = validationError
        self.isEnabled = isEnabled
    }

    public var displayName: String {
        manifest?.name ?? id
    }

    public var isValid: Bool {
        manifest != nil && executablePath != nil && validationError == nil
    }
}
