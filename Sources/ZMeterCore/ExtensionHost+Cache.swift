import Foundation

extension LocalExtensionHost {
    struct ExtensionEntryFingerprint: Equatable {
        let folderName: String
        let directoryMtime: Date?
        let manifestExists: Bool
        let manifestIsSymlink: Bool
        let manifestMtime: Date?
        let manifestSize: UInt64?
        let executablePath: String?
        let executableIsSymlink: Bool?
        let executableMtime: Date?
        let executableIsRunnable: Bool?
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

    func scanExtensions(enabled: Set<String>) -> [DiscoveredExtension] {
        let fileManager = FileManager.default
        let basePath = extensionsDirectoryURL.path(percentEncoded: false)
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: basePath, isDirectory: &isDirectory), isDirectory.boolValue else {
            return []
        }
        let children = (try? fileManager.contentsOfDirectory(
            at: extensionsDirectoryURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        )) ?? []

        var discovered: [DiscoveredExtension] = []
        for childURL in children {
            guard !Self.isSymbolicLink(at: childURL) else {
                continue
            }
            var childIsDir: ObjCBool = false
            let childPath = childURL.path(percentEncoded: false)
            guard fileManager.fileExists(atPath: childPath, isDirectory: &childIsDir), childIsDir.boolValue else {
                continue
            }
            let manifestURL = childURL.appending(component: "manifest.json", directoryHint: .notDirectory)
            let manifestPath = manifestURL.path(percentEncoded: false)
            guard fileManager.fileExists(atPath: manifestPath) || Self.isSymbolicLink(at: manifestURL) else {
                continue
            }
            discovered.append(loadExtension(in: childURL, manifestURL: manifestURL, enabled: enabled))
        }

        return Self.deduplicateDiscoveredExtensions(discovered).sorted { $0.id < $1.id }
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
        cachedExtensions: [DiscoveredExtension]?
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
        let children = (try? fileManager.contentsOfDirectory(
            at: extensionsDirectoryURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        )) ?? []

        var cachedByFolder: [String: DiscoveredExtension] = [:]
        if let cachedExtensions {
            for ext in cachedExtensions {
                cachedByFolder[ext.directoryURL.lastPathComponent] = ext
            }
        }

        let sortedChildren = children.sorted { $0.lastPathComponent < $1.lastPathComponent }
        var entries: [ExtensionEntryFingerprint] = []
        for childURL in sortedChildren {
            guard !Self.isSymbolicLink(at: childURL) else {
                continue
            }
            let childPath = childURL.path(percentEncoded: false)
            var childIsDir: ObjCBool = false
            guard fileManager.fileExists(atPath: childPath, isDirectory: &childIsDir), childIsDir.boolValue else {
                continue
            }
            entries.append(
                entryFingerprint(
                    for: childURL,
                    childPath: childPath,
                    cachedExtension: cachedByFolder[childURL.lastPathComponent],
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
        cachedExtension: DiscoveredExtension?,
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

        let execPath = cachedExtension?.executablePath
        let execIsSymlink = execPath.map { Self.isSymbolicLink(at: URL(filePath: $0, directoryHint: .notDirectory)) }
        let execAttrs = (execIsSymlink == false)
            ? execPath.flatMap { try? fileManager.attributesOfItem(atPath: $0) }
            : nil
        let execRunnable = (execIsSymlink == false) ? execPath.map { isExecutableFile($0) } : nil

        return ExtensionEntryFingerprint(
            folderName: childURL.lastPathComponent,
            directoryMtime: childAttrs?[.modificationDate] as? Date,
            manifestExists: manifestExists,
            manifestIsSymlink: manifestIsSymlink,
            manifestMtime: manifestAttrs?[.modificationDate] as? Date,
            manifestSize: manifestSize,
            executablePath: execPath,
            executableIsSymlink: execIsSymlink,
            executableMtime: execAttrs?[.modificationDate] as? Date,
            executableIsRunnable: execRunnable
        )
    }
}
