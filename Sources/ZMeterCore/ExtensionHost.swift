import Foundation

/// Discovers, validates, and prepares local manifest extensions under `~/.config/zmeter/extensions/`.
public final class LocalExtensionHost {
    public static let maxTimeoutSeconds: TimeInterval = 15
    public static let defaultTimeoutSeconds: TimeInterval = 10
    public static let maxManifestBytes = 64 * 1024
    public static let enabledExtensionsDefaultsKey = "enabledExtensionIDs.v1"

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
        readManifestData = { BoundedFileReader.readData(at: $0, maxBytes: $1, followSymlinks: false) }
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
        enabledExtensionIDs().contains(extensionID)
    }

    public func setExtensionEnabled(_ enabled: Bool, extensionID: String) {
        var enabledIDs = enabledExtensionIDs()
        if enabled {
            enabledIDs.insert(extensionID)
        } else {
            enabledIDs.remove(extensionID)
        }
        userDefaults.set(enabledIDs.sorted(), forKey: Self.enabledExtensionsDefaultsKey)
        updateCachedEnabledIDs(enabledIDs)
    }

    public func invalidateCache() {
        cacheLock.lock()
        cachedDiscovery = nil
        cacheLock.unlock()
    }

    public func discoverExtensions(forceRefresh: Bool = false) -> [DiscoveredExtension] {
        let enabled = enabledExtensionIDs()
        let cached = snapshotCachedDiscovery()
        let currentFingerprint = computeDiscoveryFingerprint(
            enabled: enabled,
            cachedExtensions: cached?.extensions
        )
        let canReuseCache = !forceRefresh
            && cached?.extensions.allSatisfy(\.isValid) == true
            && cached?.fingerprint == currentFingerprint
        if canReuseCache, let cached {
            return cached.extensions
        }
        let discovered = scanExtensions(enabled: enabled)
        let updatedFingerprint = computeDiscoveryFingerprint(
            enabled: enabled,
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
        guard !Self.isSymbolicLink(at: directoryURL) else {
            throw ExtensionValidationError.executableEscapesDirectory
        }
        let directoryName = directoryURL.lastPathComponent
        let canonicalDirectoryName = directoryURL.resolvingSymlinksInPath().standardizedFileURL.lastPathComponent
        guard manifest.id == directoryName, manifest.id == canonicalDirectoryName else {
            throw ExtensionValidationError.directoryNameMismatch(expected: directoryName, actual: manifest.id)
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
        if let legacyAccount = KeychainStore.legacyExtensionSecretAccount(
            extensionID: extensionID,
            secretID: secret.id
        ), let legacyStored = keychain.readKey(account: legacyAccount), !legacyStored.isEmpty {
            ZMeterLogger.registerSensitiveValue(legacyStored, forKey: legacyAccount)
            return (legacyStored, .keychain)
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

    private func enabledExtensionIDs() -> Set<String> {
        Set(userDefaults.stringArray(forKey: Self.enabledExtensionsDefaultsKey) ?? [])
    }

    func loadExtension(
        in directoryURL: URL,
        manifestURL: URL,
        enabled: Set<String>
    ) -> DiscoveredExtension {
        let folderID = directoryURL.lastPathComponent
        guard let dirPath = canonicalExtensionDirectoryPath(for: directoryURL) else {
            let errText = ZMeterLogger.redact(ExtensionValidationError.executableEscapesDirectory.localizedDescription)
            return invalidExtension(id: folderID, directoryURL: directoryURL, error: errText)
        }
        let resolvedManifestPath = manifestURL.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
        guard !Self.isSymbolicLink(at: manifestURL), resolvedManifestPath.hasPrefix(dirPath + "/") else {
            let errText = ZMeterLogger.redact(ExtensionValidationError.manifestEscapesDirectory.localizedDescription)
            return invalidExtension(id: folderID, directoryURL: directoryURL, error: errText)
        }
        guard let data = readManifestData(manifestURL, Self.maxManifestBytes) else {
            let errText = ZMeterLogger.redact(ExtensionValidationError.manifestTooLarge.localizedDescription)
            return invalidExtension(id: folderID, directoryURL: directoryURL, error: errText)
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
                isEnabled: enabled.contains(manifest.id)
            )
        } catch let validationError as ExtensionValidationError {
            let redacted = ZMeterLogger.redact(validationError.localizedDescription)
            return invalidExtension(id: folderID, directoryURL: directoryURL, error: redacted)
        } catch {
            let detail = ZMeterLogger.redact(error.localizedDescription)
            let message = ZMeterLogger.redact(ExtensionValidationError.malformedManifest(detail).localizedDescription)
            return invalidExtension(id: folderID, directoryURL: directoryURL, error: message)
        }
    }

    private func invalidExtension(
        id: String,
        directoryURL: URL,
        error: String
    ) -> DiscoveredExtension {
        DiscoveredExtension(
            id: id,
            directoryURL: directoryURL,
            manifest: nil,
            executablePath: nil,
            arguments: [],
            validationError: error,
            isEnabled: false
        )
    }
}
