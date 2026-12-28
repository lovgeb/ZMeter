import Foundation

/// Versioned, portable JSON representation of ZMeter user preferences.
/// Intentionally excludes Keychain API keys, Launch at Login registration,
/// machine-local CLI binary paths (`tokscalePath`, `ompPath`, `agyPath`),
/// and machine-local Local API listener settings (`localAPIEnabled`, `localAPIPort`).
public struct PortablePreferencesBundle: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1
    public static let allowedTopLevelKeys: Set<String> = [
        CodingKeys.schemaVersion.rawValue,
        CodingKeys.quotaSettings.rawValue,
        CodingKeys.subscriptions.rawValue
    ]

    public let schemaVersion: Int
    public let quotaSettings: QuotaDisplaySettings
    public let subscriptions: [String: [AgentSubscription]]

    public init(
        schemaVersion: Int = PortablePreferencesBundle.currentSchemaVersion,
        quotaSettings: QuotaDisplaySettings = .default,
        subscriptions: [String: [AgentSubscription]] = [:]
    ) {
        self.schemaVersion = schemaVersion
        self.quotaSettings = quotaSettings.sanitized
        self.subscriptions = SubscriptionPersistence.sanitize(subscriptions)
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case quotaSettings
        case subscriptions
    }

    private struct DynamicCodingKey: CodingKey {
        let stringValue: String
        let intValue: Int?

        init?(stringValue: String) {
            self.stringValue = stringValue
            intValue = nil
        }

        init?(intValue: Int) {
            stringValue = "\(intValue)"
            self.intValue = intValue
        }
    }

    public init(from decoder: Decoder) throws {
        let rawContainer: KeyedDecodingContainer<DynamicCodingKey>
        do {
            rawContainer = try decoder.container(keyedBy: DynamicCodingKey.self)
        } catch {
            throw PortablePreferencesError.invalidRootObject
        }

        let unknownKeys = rawContainer.allKeys
            .map(\.stringValue)
            .filter { !Self.allowedTopLevelKeys.contains($0) }
            .sorted()
        if !unknownKeys.isEmpty {
            throw PortablePreferencesError.unknownTopLevelKeys(unknownKeys)
        }

        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard container.contains(.schemaVersion) else {
            throw PortablePreferencesError.missingSchemaVersion
        }
        let decodedVersion: Int
        do {
            decodedVersion = try container.decode(Int.self, forKey: .schemaVersion)
        } catch {
            throw PortablePreferencesError.invalidField("schemaVersion")
        }
        guard decodedVersion == Self.currentSchemaVersion else {
            throw PortablePreferencesError.unsupportedSchemaVersion(
                found: decodedVersion,
                supported: Self.currentSchemaVersion
            )
        }

        guard container.contains(.quotaSettings) else {
            throw PortablePreferencesError.missingRequiredField(CodingKeys.quotaSettings.rawValue)
        }
        guard container.contains(.subscriptions) else {
            throw PortablePreferencesError.missingRequiredField(CodingKeys.subscriptions.rawValue)
        }

        let decodedQuotaSettings = try container.decode(QuotaDisplaySettings.self, forKey: .quotaSettings)
        let decodedSubscriptions = try container.decode([String: [AgentSubscription]].self, forKey: .subscriptions)

        schemaVersion = decodedVersion
        quotaSettings = decodedQuotaSettings.sanitized
        subscriptions = SubscriptionPersistence.sanitize(decodedSubscriptions)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(quotaSettings.sanitized, forKey: .quotaSettings)
        try container.encode(SubscriptionPersistence.sanitize(subscriptions), forKey: .subscriptions)
    }

    public var sanitized: PortablePreferencesBundle {
        PortablePreferencesBundle(
            schemaVersion: schemaVersion,
            quotaSettings: quotaSettings.sanitized,
            subscriptions: SubscriptionPersistence.sanitize(subscriptions)
        )
    }
}

public enum PortablePreferencesError: Error, LocalizedError, Equatable, Sendable {
    case emptyInput
    case malformedJSON(String)
    case invalidRootObject
    case unknownTopLevelKeys([String])
    case missingSchemaVersion
    case unsupportedSchemaVersion(found: Int, supported: Int)
    case missingRequiredField(String)
    case invalidField(String)
    case fileNotFound(String)
    case fileTooLarge(maxBytes: Int)
    case fileReadFailed(String)
    case fileWriteFailed(String)

    public var errorDescription: String? {
        localizedDescription(chinese: prefersChinese)
    }

    public func localizedDescription(chinese: Bool) -> String {
        if let ioMessage = fileErrorDescription(chinese: chinese) {
            return ioMessage
        }
        return validationErrorDescription(chinese: chinese)
    }

    private func validationErrorDescription(chinese: Bool) -> String {
        switch self {
        case .emptyInput:
            return L("Preferences file is empty.", chinese: chinese)
        case let .malformedJSON(detail):
            return String(format: L("Invalid JSON in preferences file: %@", chinese: chinese), detail)
        case .invalidRootObject:
            return L("Preferences JSON root must be an object.", chinese: chinese)
        case let .unknownTopLevelKeys(keys):
            let list = keys.joined(separator: ", ")
            return String(format: L("Unsupported top-level key(s): %@.", chinese: chinese), list)
        case .missingSchemaVersion:
            return L("Missing required field 'schemaVersion'.", chinese: chinese)
        case let .unsupportedSchemaVersion(found, supported):
            return String(
                format: L("Unsupported schemaVersion %@. Expected %@.", chinese: chinese),
                String(found),
                String(supported)
            )
        case let .missingRequiredField(field):
            return String(format: L("Missing required field '%@'.", chinese: chinese), field)
        case let .invalidField(field):
            return String(format: L("Invalid value for field '%@'.", chinese: chinese), field)
        case .fileNotFound, .fileTooLarge, .fileReadFailed, .fileWriteFailed:
            return ""
        }
    }

    private func fileErrorDescription(chinese: Bool) -> String? {
        switch self {
        case let .fileNotFound(path):
            String(format: L("Preferences file not found: %@", chinese: chinese), path)
        case let .fileTooLarge(maxBytes):
            String(
                format: L("Preferences file exceeds the %@ byte safety limit.", chinese: chinese),
                String(maxBytes)
            )
        case let .fileReadFailed(detail):
            String(format: L("Could not read preferences file: %@", chinese: chinese), detail)
        case let .fileWriteFailed(detail):
            String(format: L("Could not write preferences file: %@", chinese: chinese), detail)
        case .emptyInput, .malformedJSON, .invalidRootObject, .unknownTopLevelKeys,
             .missingSchemaVersion, .unsupportedSchemaVersion, .missingRequiredField, .invalidField:
            nil
        }
    }
}

/// Validates, serializes, exports, and atomically imports portable ZMeter preferences.
public enum PortablePreferencesStore {
    public static let defaultFileName = "zmeter-preferences.json"
    public static let maxImportFileBytes = BoundedFileReader.maxLocalConfigBytes
    public static let didImportNotification = Notification.Name(
        "com.zmeter.menubar.portablePreferencesDidImport"
    )

    /// Broadcasts a domain-scoped distributed notification with no sensitive payload
    /// so running ZMeter app instances targeting the same `UserDefaults` domain reload live.
    public static func postDidImportNotification(
        forDomain domain: String?,
        center: DistributedNotificationCenter = .default()
    ) {
        let resolvedDomain = ZMeterDefaults.canonicalDomainName(for: domain)
        center.postNotificationName(
            didImportNotification,
            object: resolvedDomain,
            userInfo: nil,
            deliverImmediately: true
        )
    }

    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    public static func makeDecoder() -> JSONDecoder {
        JSONDecoder()
    }

    /// Reads portable preferences from `defaults` without touching Keychain,
    /// Launch at Login, machine-local CLI binary path entries, or Local API listener settings.
    public static func exportBundle(
        from defaults: UserDefaults = ZMeterDefaults.shared
    ) -> PortablePreferencesBundle {
        var settings = QuotaDisplayPersistence.load(from: defaults)
        settings.setLocalAPIEnabled(false)
        settings.setLocalAPIPort(QuotaDisplaySettings.defaultLocalAPIPort)
        let subscriptions = SubscriptionPersistence.load(from: defaults)
        return PortablePreferencesBundle(
            schemaVersion: PortablePreferencesBundle.currentSchemaVersion,
            quotaSettings: settings,
            subscriptions: subscriptions
        )
    }

    /// Encodes a portable preferences bundle into pretty-printed, sorted-key JSON.
    public static func encode(_ bundle: PortablePreferencesBundle) throws -> Data {
        guard bundle.schemaVersion == PortablePreferencesBundle.currentSchemaVersion else {
            throw PortablePreferencesError.unsupportedSchemaVersion(
                found: bundle.schemaVersion,
                supported: PortablePreferencesBundle.currentSchemaVersion
            )
        }
        return try makeEncoder().encode(bundle.sanitized)
    }

    /// Encodes a portable preferences bundle into a pretty-printed, sorted-key JSON string.
    public static func encodeString(_ bundle: PortablePreferencesBundle) throws -> String {
        let data = try encode(bundle)
        guard let string = String(bytes: data, encoding: .utf8) else {
            throw PortablePreferencesError.malformedJSON("UTF-8 encoding failed.")
        }
        return string
    }

    /// Strictly validates and decodes a portable preferences JSON payload.
    public static func decode(from data: Data) throws -> PortablePreferencesBundle {
        guard !data.isEmpty else {
            throw PortablePreferencesError.emptyInput
        }
        do {
            let bundle = try makeDecoder().decode(PortablePreferencesBundle.self, from: data)
            return bundle.sanitized
        } catch let error as PortablePreferencesError {
            throw error
        } catch let decodingError as DecodingError {
            throw mapDecodingError(decodingError)
        } catch {
            throw PortablePreferencesError.malformedJSON(error.localizedDescription)
        }
    }

    /// Validates `data` completely and encodes both persisted payloads before
    /// writing either key to `defaults`, preventing partial updates on failure.
    @discardableResult
    public static func importData(
        _ data: Data,
        into defaults: UserDefaults = ZMeterDefaults.shared
    ) throws -> PortablePreferencesBundle {
        let bundle = try decode(from: data)
        return try applyBundle(bundle, into: defaults)
    }

    /// Encodes and writes a validated bundle atomically across both `UserDefaults` keys,
    /// preserving machine-local Local API settings already stored in `defaults`.
    @discardableResult
    public static func applyBundle(
        _ bundle: PortablePreferencesBundle,
        into defaults: UserDefaults = ZMeterDefaults.shared
    ) throws -> PortablePreferencesBundle {
        var mergedSettings = bundle.sanitized.quotaSettings
        let existingSettings = QuotaDisplayPersistence.load(from: defaults)
        mergedSettings.setLocalAPIEnabled(existingSettings.localAPIEnabled)
        mergedSettings.setLocalAPIPort(existingSettings.localAPIPort)
        let applied = PortablePreferencesBundle(
            schemaVersion: bundle.schemaVersion,
            quotaSettings: mergedSettings,
            subscriptions: bundle.subscriptions
        )
        let encoder = JSONEncoder()
        let quotaData = try encoder.encode(applied.quotaSettings)
        let subscriptionsData = try encoder.encode(applied.subscriptions)

        defaults.set(quotaData, forKey: QuotaDisplayPersistence.defaultsKey)
        defaults.set(subscriptionsData, forKey: SubscriptionPersistence.defaultsKey)
        return applied
    }

    /// Exports portable preferences from `defaults` and writes them atomically to `url`.
    @discardableResult
    public static func exportToFile(
        at url: URL,
        from defaults: UserDefaults = ZMeterDefaults.shared
    ) throws -> PortablePreferencesBundle {
        let bundle = exportBundle(from: defaults)
        let data = try encode(bundle)
        let parent = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            return bundle
        } catch {
            throw PortablePreferencesError.fileWriteFailed(error.localizedDescription)
        }
    }

    /// Reads and strictly validates a portable preferences file without writing to `UserDefaults`.
    public static func readBundle(from url: URL) throws -> PortablePreferencesBundle {
        let path = url.path(percentEncoded: false)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
            throw PortablePreferencesError.fileNotFound(path)
        }
        if isDirectory.boolValue {
            throw PortablePreferencesError.fileReadFailed("'\(path)' is a directory.")
        }
        if exceedsSizeLimit(atPath: path) {
            throw PortablePreferencesError.fileTooLarge(maxBytes: maxImportFileBytes)
        }
        guard let data = BoundedFileReader.readData(at: url, maxBytes: maxImportFileBytes) else {
            throw PortablePreferencesError.fileReadFailed(
                "Unable to read regular file at '\(path)'."
            )
        }
        return try decode(from: data)
    }

    /// Reads, validates, and atomically imports a portable preferences file into `defaults`.
    @discardableResult
    public static func importFromFile(
        at url: URL,
        into defaults: UserDefaults = ZMeterDefaults.shared
    ) throws -> PortablePreferencesBundle {
        let bundle = try readBundle(from: url)
        return try applyBundle(bundle, into: defaults)
    }

    private static func exceedsSizeLimit(atPath path: String) -> Bool {
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        return size > Int64(maxImportFileBytes)
    }

    private static func mapDecodingError(_ error: DecodingError) -> PortablePreferencesError {
        switch error {
        case let .dataCorrupted(context):
            if let underlying = context.underlyingError {
                return .malformedJSON(underlying.localizedDescription)
            }
            if !context.codingPath.isEmpty {
                return .invalidField(formatCodingPath(context.codingPath))
            }
            return .malformedJSON(context.debugDescription)
        case let .keyNotFound(key, context):
            let path = formatCodingPath(context.codingPath + [key])
            return .missingRequiredField(path)
        case let .typeMismatch(_, context):
            if context.codingPath.isEmpty {
                return .invalidRootObject
            }
            return .invalidField(formatCodingPath(context.codingPath))
        case let .valueNotFound(_, context):
            let path = formatCodingPath(context.codingPath)
            return .invalidField(path.isEmpty ? "root" : path)
        @unknown default:
            return .malformedJSON(error.localizedDescription)
        }
    }

    private static func formatCodingPath(_ codingPath: [CodingKey]) -> String {
        codingPath.map(\.stringValue).joined(separator: ".")
    }
}
