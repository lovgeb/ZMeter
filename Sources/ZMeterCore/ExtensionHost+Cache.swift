import Foundation

extension LocalExtensionHost {
    struct ExecutableFingerprint: Equatable {
        let candidatePath: String
        let exists: Bool
        let isSymlink: Bool
        let resolvedPath: String
        let mtime: Date?
        let isRunnable: Bool
    }

    struct ExtensionEntryFingerprint: Equatable {
        let folderName: String
        let directoryMtime: Date?
        let manifestExists: Bool
        let manifestIsSymlink: Bool
        let manifestMtime: Date?
        let manifestSize: UInt64?
        let executable: ExecutableFingerprint?
    }

    struct DiscoveryFingerprint: Equatable {
        let directoryExists: Bool
        let directoryMtime: Date?
        let enabledIDs: Set<String>
        let entries: [ExtensionEntryFingerprint]
    }

    struct CachedDiscovery {
        var fingerprint: DiscoveryFingerprint
        var extensions: [DiscoveredExtension]
    }

    static func defaultEnumerateDirectory(_ url: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        )) ?? []
    }

    func snapshotCachedDiscovery() -> CachedDiscovery? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return cachedDiscovery
    }

    func storeCachedDiscovery(_ discovery: CachedDiscovery) {
        cacheLock.lock()
        cachedDiscovery = discovery
        cacheLock.unlock()
    }

    func scanExtensionsWithFingerprint(enabled: Set<String>) -> CachedDiscovery {
        let fileManager = FileManager.default
        let basePath = extensionsDirectoryURL.path(percentEncoded: false)
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: basePath, isDirectory: &isDirectory), isDirectory.boolValue else {
            let emptyFingerprint = DiscoveryFingerprint(
                directoryExists: false,
                directoryMtime: nil,
                enabledIDs: enabled,
                entries: []
            )
            return CachedDiscovery(fingerprint: emptyFingerprint, extensions: [])
        }
        let dirAttrs = try? fileManager.attributesOfItem(atPath: basePath)
        let dirMtime = dirAttrs?[.modificationDate] as? Date
        let sortedChildren = enumerateDirectory(extensionsDirectoryURL)
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        var discovered: [DiscoveredExtension] = []
        var entries: [ExtensionEntryFingerprint] = []
        for childURL in sortedChildren {
            guard let scannedChild = scanChildDirectory(childURL, enabled: enabled, fileManager: fileManager) else {
                continue
            }
            if let ext = scannedChild.discovered {
                discovered.append(ext)
            }
            entries.append(scannedChild.entry)
        }

        let fingerprint = DiscoveryFingerprint(
            directoryExists: true,
            directoryMtime: dirMtime,
            enabledIDs: enabled,
            entries: entries
        )
        let sortedExtensions = Self.deduplicateDiscoveredExtensions(discovered).sorted { $0.id < $1.id }
        return CachedDiscovery(fingerprint: fingerprint, extensions: sortedExtensions)
    }

    private func scanChildDirectory(
        _ childURL: URL,
        enabled: Set<String>,
        fileManager: FileManager
    ) -> (discovered: DiscoveredExtension?, entry: ExtensionEntryFingerprint)? {
        guard !Self.isSymbolicLink(at: childURL) else { return nil }
        var childIsDir: ObjCBool = false
        let childPath = childURL.path(percentEncoded: false)
        guard fileManager.fileExists(atPath: childPath, isDirectory: &childIsDir), childIsDir.boolValue else {
            return nil
        }
        let manifestURL = childURL.appending(component: "manifest.json", directoryHint: .notDirectory)
        let manifestPath = manifestURL.path(percentEncoded: false)
        let manifestExists = fileManager.fileExists(atPath: manifestPath) || Self.isSymbolicLink(at: manifestURL)
        let loaded = manifestExists ? loadExtension(in: childURL, manifestURL: manifestURL, enabled: enabled) : nil
        let entry = entryFingerprint(
            for: childURL,
            childPath: childPath,
            candidateExecutablePath: loaded?.candidateExecutablePath,
            fileManager: fileManager
        )
        return (loaded?.discovered, entry)
    }

    func updateCachedEnabledIDs(_ enabled: Set<String>) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        guard var current = cachedDiscovery else { return }
        current.fingerprint = DiscoveryFingerprint(
            directoryExists: current.fingerprint.directoryExists,
            directoryMtime: current.fingerprint.directoryMtime,
            enabledIDs: enabled,
            entries: current.fingerprint.entries
        )
        current.extensions = current.extensions.map { ext in
            DiscoveredExtension(
                id: ext.id,
                directoryURL: ext.directoryURL,
                manifest: ext.manifest,
                executablePath: ext.executablePath,
                arguments: ext.arguments,
                validationError: ext.validationError,
                isEnabled: ext.isValid && enabled.contains(ext.id)
            )
        }
        cachedDiscovery = current
    }

    func computeDiscoveryFingerprint(
        enabled: Set<String>,
        cachedFingerprint: DiscoveryFingerprint
    ) -> DiscoveryFingerprint {
        let fileManager = FileManager.default
        let basePath = extensionsDirectoryURL.path(percentEncoded: false)
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: basePath, isDirectory: &isDirectory), isDirectory.boolValue else {
            return DiscoveryFingerprint(
                directoryExists: false,
                directoryMtime: nil,
                enabledIDs: enabled,
                entries: []
            )
        }
        let dirAttrs = try? fileManager.attributesOfItem(atPath: basePath)
        let dirMtime = dirAttrs?[.modificationDate] as? Date
        let sortedChildren = enumerateDirectory(extensionsDirectoryURL)
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        var candidateByFolder: [String: String] = [:]
        for entry in cachedFingerprint.entries {
            if let candidatePath = entry.executable?.candidatePath {
                candidateByFolder[entry.folderName] = candidatePath
            }
        }

        var entries: [ExtensionEntryFingerprint] = []
        for childURL in sortedChildren {
            guard !Self.isSymbolicLink(at: childURL) else { continue }
            let childPath = childURL.path(percentEncoded: false)
            var childIsDir: ObjCBool = false
            guard fileManager.fileExists(atPath: childPath, isDirectory: &childIsDir), childIsDir.boolValue else {
                continue
            }
            entries.append(
                entryFingerprint(
                    for: childURL,
                    childPath: childPath,
                    candidateExecutablePath: candidateByFolder[childURL.lastPathComponent],
                    fileManager: fileManager
                )
            )
        }

        return DiscoveryFingerprint(
            directoryExists: true,
            directoryMtime: dirMtime,
            enabledIDs: enabled,
            entries: entries
        )
    }

    private func entryFingerprint(
        for childURL: URL,
        childPath: String,
        candidateExecutablePath: String?,
        fileManager: FileManager
    ) -> ExtensionEntryFingerprint {
        let childAttrs = try? fileManager.attributesOfItem(atPath: childPath)
        let manifestURL = childURL.appending(component: "manifest.json", directoryHint: .notDirectory)
        let manifestPath = manifestURL.path(percentEncoded: false)
        let manifestIsSymlink = Self.isSymbolicLink(at: manifestURL)
        let manifestExists = fileManager.fileExists(atPath: manifestPath) || manifestIsSymlink
        let manifestAttrs = (!manifestIsSymlink && manifestExists)
            ? (try? fileManager.attributesOfItem(atPath: manifestPath))
            : nil
        let manifestSize = (manifestAttrs?[.size] as? NSNumber)?.uint64Value
        let executable = candidateExecutablePath.map {
            executableFingerprint(for: $0, fileManager: fileManager)
        }

        return ExtensionEntryFingerprint(
            folderName: childURL.lastPathComponent,
            directoryMtime: childAttrs?[.modificationDate] as? Date,
            manifestExists: manifestExists,
            manifestIsSymlink: manifestIsSymlink,
            manifestMtime: manifestAttrs?[.modificationDate] as? Date,
            manifestSize: manifestSize,
            executable: executable
        )
    }

    private func executableFingerprint(
        for candidatePath: String,
        fileManager: FileManager
    ) -> ExecutableFingerprint {
        let candidateURL = URL(filePath: candidatePath, directoryHint: .notDirectory)
        let isSymlink = Self.isSymbolicLink(at: candidateURL)
        let resolvedPath = candidateURL.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
        var targetIsDir: ObjCBool = false
        let targetFileExists = fileManager.fileExists(atPath: resolvedPath, isDirectory: &targetIsDir)
            && !targetIsDir.boolValue
        let exists = targetFileExists || isSymlink
        let attrs = targetFileExists ? (try? fileManager.attributesOfItem(atPath: resolvedPath)) : nil
        let isRunnable = targetFileExists ? isExecutableFile(resolvedPath) : false

        return ExecutableFingerprint(
            candidatePath: candidatePath,
            exists: exists,
            isSymlink: isSymlink,
            resolvedPath: resolvedPath,
            mtime: attrs?[.modificationDate] as? Date,
            isRunnable: isRunnable
        )
    }
}
