import Foundation

/// Discovers, validates, and prepares local manifest extensions under `~/.config/zmeter/extensions/`.
public final class LocalExtensionHost {
    public static let maxTimeoutSeconds: TimeInterval = 15
    public static let defaultTimeoutSeconds: TimeInterval = 10
    public static let maxManifestBytes = 64 * 1024
    public static let disabledExtensionsDefaultsKey = "disabledExtensionIDs.v1"

    public static var defaultExtensionsDirectoryURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".config/zmeter/extensions", directoryHint: .isDirectory)
    }

    public let extensionsDirectoryURL: URL
    private let userDefaults: UserDefaults
    let isExecutableFile: (String) -> Bool
    private let readManifestData: (URL, Int) -> Data?
    let cacheLock = NSLock()
    var cachedDiscovery: CachedDiscovery?

    public init(
        extensionsDirectoryURL: URL? = nil,
        userDefaults: UserDefaults = .standard,
        isExecutableFile: @escaping (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) {
        self.extensionsDirectoryURL = extensionsDirectoryURL ?? Self.defaultExtensionsDirectoryURL
        self.userDefaults = userDefaults
        self.isExecutableFile = isExecutableFile
        readManifestData = { BoundedFileReader.readData(at: $0, maxBytes: $1) }
    }

    init(
        extensionsDirectoryURL: URL? = nil,
        userDefaults: UserDefaults = .standard,
        isExecutableFile: @escaping (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) },
        readManifestData: @escaping (URL, Int) -> Data?
    ) {
        self.extensionsDirectoryURL = extensionsDirectoryURL ?? Self.defaultExtensionsDirectoryURL
        self.userDefaults = userDefaults
        self.isExecutableFile = isExecutableFile
        self.readManifestData = readManifestData
    }

    public func isExtensionEnabled(_ extensionID: String) -> Bool {
        !disabledExtensionIDs().contains(extensionID)
    }

    public func setExtensionEnabled(_ enabled: Bool, extensionID: String) {
        var disabled = disabledExtensionIDs()
        if enabled {
            disabled.remove(extensionID)
        } else {
            disabled.insert(extensionID)
        }
        userDefaults.set(disabled.sorted(), forKey: Self.disabledExtensionsDefaultsKey)
        updateCachedDisabledIDs(disabled)
    }

    public func invalidateCache() {
        cacheLock.lock()
        cachedDiscovery = nil
        cacheLock.unlock()
    }

    public func discoverExtensions(forceRefresh: Bool = false) -> [DiscoveredExtension] {
        let disabled = disabledExtensionIDs()
        let cached = snapshotCachedDiscovery()
        let currentFingerprint = computeDiscoveryFingerprint(
            disabled: disabled,
            cachedExtensions: cached?.extensions
        )
        if !forceRefresh, let cached, cached.fingerprint == currentFingerprint {
            return cached.extensions
        }
        let discovered = scanExtensions(disabled: disabled)
        let updatedFingerprint = computeDiscoveryFingerprint(
            disabled: disabled,
            cachedExtensions: discovered
        )
        storeCachedDiscovery(CachedDiscovery(fingerprint: updatedFingerprint, extensions: discovered))
        return discovered
    }

    public func validateManifest(
        _ manifest: ExtensionManifest,
        in directoryURL: URL
    ) throws -> (executablePath: String, arguments: [String]) {
        guard manifest.schemaVersion == ExtensionManifest.currentSchemaVersion else {
            throw ExtensionValidationError.unsupportedSchemaVersion(manifest.schemaVersion)
        }
        guard Self.isValidExtensionID(manifest.id) else {
            throw ExtensionValidationError.invalidIdentifier(manifest.id)
        }
        guard !manifest.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ExtensionValidationError.emptyName
        }
        if let timeout = manifest.timeoutSeconds, !timeout.isFinite || timeout <= 0 {
            throw ExtensionValidationError.invalidTimeout
        }
        try validateSecrets(manifest.secrets)
        return try resolveExecutable(command: manifest.command, in: directoryURL)
    }

    public static func resolveSecret(
        _ secret: ExtensionSecretDescriptor,
        extensionID: String,
        keychain: APIKeyStoring,
        environment: [String: String]
    ) -> (value: String?, source: APIKeySource) {
        let account = KeychainStore.extensionSecretAccount(extensionID: extensionID, secretID: secret.id)
        if let stored = keychain.readKey(account: account), !stored.isEmpty {
            ZMeterLogger.registerSensitiveValue(stored, forKey: account)
            return (stored, .keychain)
        }
        let envVar = secret.resolvedEnvVar
        if let rawEnv = environment[envVar] {
            let trimmed = rawEnv.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                ZMeterLogger.registerSensitiveValue(trimmed, forKey: account)
                return (trimmed, .environment)
            }
        }
        ZMeterLogger.registerSensitiveValue(nil, forKey: account)
        return (nil, .none)
    }

    public static func resolvedEnvironment(
        for discovered: DiscoveredExtension,
        keychain: APIKeyStoring,
        environment: [String: String]
    ) -> (environment: [String: String], missingRequiredSecrets: [String]) {
        guard let manifest = discovered.manifest else {
            return ([:], [])
        }
        var injected: [String: String] = ["ZMETER_EXTENSION_ID": manifest.id]
        var missingRequired: [String] = []
        for secret in manifest.secrets {
            let resolved = resolveSecret(
                secret,
                extensionID: manifest.id,
                keychain: keychain,
                environment: environment
            )
            if let value = resolved.value, !value.isEmpty {
                injected[secret.resolvedEnvVar] = value
            } else if secret.required {
                missingRequired.append(secret.label)
            }
        }
        return (injected, missingRequired)
    }

    public static func parseQuotaOutput(_ data: Data) throws -> [ProviderQuota] {
        let trimmed = trimmingLeadingJSONNoise(data)
        let decoder = makeQuotaDecoder()
        if let list = try? decoder.decode([ProviderQuota].self, from: trimmed) {
            guard !list.isEmpty else { throw TokscaleError.invalidOutput }
            return list
        }
        if let single = try? decoder.decode(ProviderQuota.self, from: trimmed) {
            return [single]
        }
        throw TokscaleError.invalidOutput
    }

    private func disabledExtensionIDs() -> Set<String> {
        Set(userDefaults.stringArray(forKey: Self.disabledExtensionsDefaultsKey) ?? [])
    }

    func loadExtension(
        in directoryURL: URL,
        manifestURL: URL,
        disabled: Set<String>
    ) -> DiscoveredExtension {
        let folderID = directoryURL.lastPathComponent
        guard let data = readManifestData(manifestURL, Self.maxManifestBytes) else {
            let errText = ZMeterLogger.redact(ExtensionValidationError.manifestTooLarge.localizedDescription)
            return invalidExtension(id: folderID, directoryURL: directoryURL, error: errText, disabled: disabled)
        }
        do {
            let manifest = try JSONDecoder().decode(ExtensionManifest.self, from: data)
            let resolved = try validateManifest(manifest, in: directoryURL)
            return DiscoveredExtension(
                id: manifest.id,
                directoryURL: directoryURL,
                manifest: manifest,
                executablePath: resolved.executablePath,
                arguments: resolved.arguments,
                validationError: nil,
                isEnabled: !disabled.contains(manifest.id)
            )
        } catch let validationError as ExtensionValidationError {
            let redacted = ZMeterLogger.redact(validationError.localizedDescription)
            return invalidExtension(id: folderID, directoryURL: directoryURL, error: redacted, disabled: disabled)
        } catch {
            let detail = ZMeterLogger.redact(error.localizedDescription)
            let message = ZMeterLogger.redact(ExtensionValidationError.malformedManifest(detail).localizedDescription)
            return invalidExtension(id: folderID, directoryURL: directoryURL, error: message, disabled: disabled)
        }
    }

    private func invalidExtension(
        id: String,
        directoryURL: URL,
        error: String,
        disabled: Set<String>
    ) -> DiscoveredExtension {
        DiscoveredExtension(
            id: id,
            directoryURL: directoryURL,
            manifest: nil,
            executablePath: nil,
            arguments: [],
            validationError: error,
            isEnabled: !disabled.contains(id)
        )
    }

    private func validateSecrets(_ secrets: [ExtensionSecretDescriptor]) throws {
        var seenIDs = Set<String>()
        for secret in secrets {
            guard Self.isValidSecretID(secret.id) else {
                throw ExtensionValidationError.invalidSecretDescriptor(secret.id)
            }
            guard seenIDs.insert(secret.id).inserted else {
                throw ExtensionValidationError.duplicateSecretID(secret.id)
            }
            let envVar = secret.resolvedEnvVar
            guard Self.isValidExtensionEnvVar(envVar) else {
                throw ExtensionValidationError.invalidSecretEnvVar(envVar)
            }
        }
    }

    private func resolveExecutable(
        command: [String],
        in directoryURL: URL
    ) throws -> (executablePath: String, arguments: [String]) {
        let rawExecutable = command.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !rawExecutable.isEmpty else {
            throw ExtensionValidationError.emptyCommand
        }
        if rawExecutable.hasPrefix("/") || rawExecutable.hasPrefix("~") {
            throw ExtensionValidationError.executableEscapesDirectory
        }
        let resolvedDir = directoryURL.resolvingSymlinksInPath().standardizedFileURL
        let candidateURL = resolvedDir.appending(path: rawExecutable).resolvingSymlinksInPath().standardizedFileURL
        let dirPath = Self.normalizedDirectoryPath(resolvedDir.path(percentEncoded: false))
        let execPath = candidateURL.path(percentEncoded: false)
        guard execPath.hasPrefix(dirPath + "/") else {
            throw ExtensionValidationError.executableEscapesDirectory
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: execPath, isDirectory: &isDirectory), !isDirectory.boolValue else {
            throw ExtensionValidationError.executableNotFound
        }
        guard isExecutableFile(execPath) else {
            throw ExtensionValidationError.executableNotRunnable
        }
        return (execPath, Array(command.dropFirst()))
    }
}

private extension LocalExtensionHost {
    static func normalizedDirectoryPath(_ path: String) -> String {
        var normalized = path
        while normalized.count > 1, normalized.hasSuffix("/") {
            normalized.removeLast()
        }
        return normalized
    }

    static func isValidExtensionID(_ value: String) -> Bool {
        let bytes = value.utf8
        guard !bytes.isEmpty, bytes.count <= 64, let first = bytes.first,
              isLowerASCIIAlphaNum(first) else { return false }
        return bytes.dropFirst().allSatisfy {
            isLowerASCIIAlphaNum($0) || $0 == 0x2D || $0 == 0x2E || $0 == 0x5F
        }
    }

    static func isValidSecretID(_ value: String) -> Bool {
        let bytes = value.utf8
        guard !bytes.isEmpty, bytes.count <= 64, let first = bytes.first, isASCIIAlphaNum(first) else { return false }
        return bytes.dropFirst().allSatisfy {
            isASCIIAlphaNum($0) || $0 == 0x2D || $0 == 0x2E || $0 == 0x5F
        }
    }

    static func isValidExtensionEnvVar(_ value: String) -> Bool {
        guard value.hasPrefix("ZMETER_"), value.count > 7, value.count <= 80 else { return false }
        return value.utf8.allSatisfy { byte in
            (0x30 ... 0x39).contains(byte) || (0x41 ... 0x5A).contains(byte) || byte == 0x5F
        }
    }

    static func isLowerASCIIAlphaNum(_ byte: UInt8) -> Bool {
        (0x30 ... 0x39).contains(byte) || (0x61 ... 0x7A).contains(byte)
    }

    static func isASCIIAlphaNum(_ byte: UInt8) -> Bool {
        (0x30 ... 0x39).contains(byte) || (0x41 ... 0x5A).contains(byte) || (0x61 ... 0x7A).contains(byte)
    }

    static func makeQuotaDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { dateDecoder in
            let container = try dateDecoder.singleValueContainer()
            if let text = try? container.decode(String.self) {
                if let parsed = QuotaParser.parseDate(text) {
                    return parsed
                }
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid date string")
            }
            if let numeric = try? container.decode(Double.self), numeric.isFinite {
                return Date(timeIntervalSinceReferenceDate: numeric)
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported date value")
        }
        return decoder
    }

    static func trimmingLeadingJSONNoise(_ data: Data) -> Data {
        let candidates = [
            data.firstIndex(of: UInt8(ascii: "{")),
            data.firstIndex(of: UInt8(ascii: "["))
        ].compactMap { $0 }
        guard let start = candidates.min() else { return data }
        return Data(data[start...])
    }
}
