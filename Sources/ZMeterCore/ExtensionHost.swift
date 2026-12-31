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
    let enumerateDirectory: (URL) -> [URL]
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
        enumerateDirectory = Self.defaultEnumerateDirectory
    }

    init(
        extensionsDirectoryURL: URL? = nil,
        userDefaults: UserDefaults = .standard,
        isExecutableFile: @escaping (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) },
        readManifestData: @escaping (URL, Int) -> Data? = {
            BoundedFileReader.readData(at: $0, maxBytes: $1, followSymlinks: false)
        },
        enumerateDirectory: @escaping (URL) -> [URL] = LocalExtensionHost.defaultEnumerateDirectory
    ) {
        self.extensionsDirectoryURL = extensionsDirectoryURL ?? Self.defaultExtensionsDirectoryURL
        self.userDefaults = userDefaults
        self.isExecutableFile = isExecutableFile
        self.readManifestData = readManifestData
        self.enumerateDirectory = enumerateDirectory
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
        if !forceRefresh, let cached = snapshotCachedDiscovery() {
            let currentFingerprint = computeDiscoveryFingerprint(
                enabled: enabled,
                cachedFingerprint: cached.fingerprint
            )
            if cached.fingerprint == currentFingerprint {
                return cached.extensions
            }
        }
        let scanned = scanExtensionsWithFingerprint(enabled: enabled)
        storeCachedDiscovery(scanned)
        return scanned.extensions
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
        let envVar = secret.resolvedEnvVar
        if let rawEnv = environment[envVar] {
            let trimmed = rawEnv.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                ZMeterLogger.registerSensitiveValue(trimmed, forKey: account)
                return (trimmed, .environment)
            }
        }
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
        let backgroundKeychain = keychain.nonInteractive
        var injected: [String: String] = ["ZMETER_EXTENSION_ID": manifest.id]
        var missingRequired: [String] = []
        for secret in manifest.secrets {
            let resolved = resolveSecret(
                secret,
                extensionID: manifest.id,
                keychain: backgroundKeychain,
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

    struct LoadedExtension {
        let discovered: DiscoveredExtension
        let candidateExecutablePath: String?
    }

    func loadExtension(
        in directoryURL: URL,
        manifestURL: URL,
        enabled: Set<String>
    ) -> LoadedExtension {
        let folderID = directoryURL.lastPathComponent
        guard let dirPath = canonicalExtensionDirectoryPath(for: directoryURL) else {
            return invalidLoaded(id: folderID, directoryURL: directoryURL, error: .executableEscapesDirectory)
        }
        let resolvedManifestPath = manifestURL.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
        guard !Self.isSymbolicLink(at: manifestURL), resolvedManifestPath.hasPrefix(dirPath + "/") else {
            return invalidLoaded(id: folderID, directoryURL: directoryURL, error: .manifestEscapesDirectory)
        }
        guard let data = readManifestData(manifestURL, Self.maxManifestBytes) else {
            return invalidLoaded(id: folderID, directoryURL: directoryURL, error: .manifestTooLarge)
        }
        var candidatePath: String?
        do {
            let manifest = try JSONDecoder().decode(ExtensionManifest.self, from: data)
            candidatePath = candidateExecutablePath(for: manifest.command, in: directoryURL)
            let resolved = try validateManifest(manifest, in: directoryURL)
            let discovered = DiscoveredExtension(
                id: manifest.id,
                directoryURL: directoryURL,
                manifest: manifest,
                executablePath: resolved.executablePath,
                arguments: resolved.arguments,
                validationError: nil,
                isEnabled: enabled.contains(manifest.id)
            )
            return LoadedExtension(
                discovered: discovered,
                candidateExecutablePath: candidatePath ?? resolved.executablePath
            )
        } catch let validationError as ExtensionValidationError {
            return invalidLoaded(
                id: folderID,
                directoryURL: directoryURL,
                error: validationError,
                candidateExecutablePath: candidatePath
            )
        } catch {
            let detail = ZMeterLogger.redact(error.localizedDescription)
            return invalidLoaded(
                id: folderID,
                directoryURL: directoryURL,
                error: .malformedManifest(detail),
                candidateExecutablePath: candidatePath
            )
        }
    }

    private func invalidLoaded(
        id: String,
        directoryURL: URL,
        error: ExtensionValidationError,
        candidateExecutablePath: String? = nil
    ) -> LoadedExtension {
        let redacted = ZMeterLogger.redact(error.localizedDescription)
        let discovered = DiscoveredExtension(
            id: id,
            directoryURL: directoryURL,
            manifest: nil,
            executablePath: nil,
            arguments: [],
            validationError: redacted,
            isEnabled: false
        )
        return LoadedExtension(discovered: discovered, candidateExecutablePath: candidateExecutablePath)
    }
}
