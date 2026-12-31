import Foundation

extension IncrementalJSONLSessionStore {
    private static var directoryEntryKeys: Set<URLResourceKey> {
        [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey]
    }

    private static var fileStatKeys: Set<URLResourceKey> {
        [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]
    }

    mutating func sync<SourceKind>(
        sources: [(roots: [URL], kind: SourceKind)],
        request: IncrementalSessionSyncRequest,
        canReuse: (Entry) -> Bool = { _ in true },
        parse: (DiscoveredSessionFile<SourceKind>, Entry?) -> Entry?
    ) -> IncrementalSessionSyncResult {
        withoutActuallyEscaping(canReuse) { escapingCanReuse in
            withoutActuallyEscaping(parse) { escapingParse in
                let handlers = SessionStoreSyncHandlers(canReuse: escapingCanReuse, parse: escapingParse)
                return syncWithHandlers(sources: sources, request: request, handlers: handlers)
            }
        }
    }
}

private extension IncrementalJSONLSessionStore {
    mutating func syncWithHandlers<SourceKind>(
        sources: [(roots: [URL], kind: SourceKind)],
        request: IncrementalSessionSyncRequest,
        handlers: SessionStoreSyncHandlers<Entry, SourceKind>
    ) -> IncrementalSessionSyncResult {
        loadCacheIfNeeded(now: request.now)

        let timeZoneChanged = cachedTimeZoneID != nil && cachedTimeZoneID != request.timeZoneID
        if timeZoneChanged {
            cache.removeAll()
        }
        cachedTimeZoneID = request.timeZoneID

        let needsColdSweep = shouldRunColdSweep(now: request.now, forceFullScan: request.forceFullScan)
        var context = SessionStoreWalkContext(request: request, timeZoneChanged: timeZoneChanged)

        if canUseWarmPath(
            rootGroups: sources.map(\.roots),
            request: request,
            needsColdSweep: needsColdSweep,
            timeZoneChanged: timeZoneChanged
        ) {
            runWarmRefresh(sources: sources, handlers: handlers, context: &context)
        } else {
            if hasCompletedFullScan, request.forceFullScan || needsColdSweep {
                context.result.coldReconciliationSweeps += 1
            }
            runFullDirectoryWalk(sources: sources, handlers: handlers, context: &context)
            if request.forceFullScan || needsColdSweep || lastColdSweepAt == nil {
                lastColdSweepAt = request.now
            }
        }

        let didChange = context.dirty || cache.hasPendingLegacyMigration
        if didChange {
            cache.compactStaleHot(
                now: request.now,
                recentlyUpdated: context.updatedKeys,
                activityDate: Self.activityDate(for:)
            )
            if let cacheName {
                cache.persistIfNeeded(name: cacheName, in: cacheDir, now: request.now)
            }
        }
        context.result.didChange = didChange
        return context.result
    }

    func shouldRunColdSweep(now: Date, forceFullScan: Bool) -> Bool {
        if forceFullScan { return true }
        guard hasCompletedFullScan, let lastColdSweepAt else { return false }
        return now.timeIntervalSince(lastColdSweepAt) >= coldReconciliationInterval
    }

    func canUseWarmPath(
        rootGroups: [[URL]],
        request: IncrementalSessionSyncRequest,
        needsColdSweep: Bool,
        timeZoneChanged: Bool
    ) -> Bool {
        guard hasCompletedFullScan,
              !request.forceFullScan,
              !request.cacheInvalidated,
              !needsColdSweep,
              !timeZoneChanged else { return false }
        return !rootsChanged(rootGroups: rootGroups)
    }

    func rootsChanged(rootGroups: [[URL]]) -> Bool {
        var currentRoots: [String: Int] = [:]
        for (sourceIndex, roots) in rootGroups.enumerated() {
            for root in roots {
                currentRoots[root.path(percentEncoded: false)] = sourceIndex
            }
        }
        guard currentRoots.count == trackedRoots.count else { return true }
        for (rootPath, sourceIndex) in currentRoots {
            guard let previous = trackedRoots[rootPath], previous.sourceIndex == sourceIndex else {
                return true
            }
            let existsNow = statModificationDate(at: URL(filePath: rootPath)) != nil
            if existsNow != previous.exists {
                return true
            }
        }
        return false
    }

    mutating func runFullDirectoryWalk<SourceKind>(
        sources: [(roots: [URL], kind: SourceKind)],
        handlers: SessionStoreSyncHandlers<Entry, SourceKind>,
        context: inout SessionStoreWalkContext
    ) {
        var nextRoots: [String: TrackedSessionRootState] = [:]
        var nextDirectories: [String: TrackedSessionDirectoryState] = [:]

        for (sourceIndex, source) in sources.enumerated() {
            for root in source.roots {
                let rootPath = root.path(percentEncoded: false)
                let rootMtime = statModificationDate(at: root)
                nextRoots[rootPath] = TrackedSessionRootState(sourceIndex: sourceIndex, exists: rootMtime != nil)
                guard let rootMtime else { continue }
                let target = DirectoryWalkTarget(
                    url: root,
                    dirPath: rootPath,
                    mtime: rootMtime,
                    sourceIndex: sourceIndex,
                    kind: source.kind
                )
                walkDirectory(target, into: &nextDirectories, handlers: handlers, context: &context)
            }
        }

        let previousCount = count
        cache.prune(keeping: context.activeKeys)
        if count != previousCount {
            context.dirty = true
        }
        pruneInMemoryPathMaps(keepingPaths: context.activePaths, keepingKeys: context.activeKeys)
        trackedRoots = nextRoots
        trackedDirectories = nextDirectories
        hasCompletedFullScan = true
    }

    mutating func runWarmRefresh<SourceKind>(
        sources: [(roots: [URL], kind: SourceKind)],
        handlers: SessionStoreSyncHandlers<Entry, SourceKind>,
        context: inout SessionStoreWalkContext
    ) {
        for dirPath in Array(trackedDirectories.keys) {
            guard !context.visitedDirs.contains(dirPath),
                  let tracked = trackedDirectories[dirPath],
                  tracked.sourceIndex < sources.count else { continue }
            let dirURL = URL(filePath: dirPath)
            let currentMtime = statModificationDate(at: dirURL)
            if currentMtime == tracked.mtime {
                continue
            }
            guard let currentMtime else {
                if !FileManager.default.fileExists(atPath: dirPath) {
                    pruneTrackedDirectoryTree(at: dirPath, context: &context)
                }
                continue
            }
            let target = DirectoryWalkTarget(
                url: dirURL,
                dirPath: dirPath,
                mtime: currentMtime,
                sourceIndex: tracked.sourceIndex,
                kind: sources[tracked.sourceIndex].kind
            )
            rescanChangedDirectory(target, previous: tracked, handlers: handlers, context: &context)
        }

        let hotKeys = Set(cache.hot.keys).union(retryKeys)
        for key in hotKeys where !context.activeKeys.contains(key) {
            restatHotFile(forKey: key, sources: sources, handlers: handlers, context: &context)
        }
    }

    mutating func rescanChangedDirectory<SourceKind>(
        _ target: DirectoryWalkTarget<SourceKind>,
        previous: TrackedSessionDirectoryState,
        handlers: SessionStoreSyncHandlers<Entry, SourceKind>,
        context: inout SessionStoreWalkContext
    ) {
        guard let snapshot = scanDirectoryEntries(target, handlers: handlers, context: &context) else { return }

        for vanishedFile in previous.files where !snapshot.files.contains(vanishedFile) {
            removeTrackedFile(atPath: vanishedFile, context: &context)
        }
        for vanishedSubdir in previous.subdirectories where !snapshot.subdirectories.contains(vanishedSubdir) {
            pruneTrackedDirectoryTree(at: vanishedSubdir, context: &context)
        }

        trackedDirectories[target.dirPath] = TrackedSessionDirectoryState(
            mtime: target.mtime,
            sourceIndex: target.sourceIndex,
            files: snapshot.files,
            subdirectories: snapshot.subdirectories
        )

        var discovered: [String: TrackedSessionDirectoryState] = [:]
        for child in snapshot.childDirectories
            where trackedDirectories[child.dirPath] == nil && discovered[child.dirPath] == nil
        {
            let childTarget = target.child(child)
            walkDirectory(childTarget, into: &discovered, handlers: handlers, context: &context)
        }
        if !discovered.isEmpty {
            trackedDirectories.merge(discovered) { _, new in new }
        }
    }

    mutating func walkDirectory<SourceKind>(
        _ target: DirectoryWalkTarget<SourceKind>,
        into targetDirectories: inout [String: TrackedSessionDirectoryState],
        handlers: SessionStoreSyncHandlers<Entry, SourceKind>,
        context: inout SessionStoreWalkContext
    ) {
        guard let snapshot = scanDirectoryEntries(target, handlers: handlers, context: &context) else { return }

        targetDirectories[target.dirPath] = TrackedSessionDirectoryState(
            mtime: target.mtime,
            sourceIndex: target.sourceIndex,
            files: snapshot.files,
            subdirectories: snapshot.subdirectories
        )

        for child in snapshot.childDirectories {
            walkDirectory(target.child(child), into: &targetDirectories, handlers: handlers, context: &context)
        }
    }

    mutating func scanDirectoryEntries<SourceKind>(
        _ target: DirectoryWalkTarget<SourceKind>,
        handlers: SessionStoreSyncHandlers<Entry, SourceKind>,
        context: inout SessionStoreWalkContext
    ) -> DirectoryScanSnapshot? {
        guard let entries = listDirectoryEntries(at: target.url) else { return nil }
        context.result.directoriesVisited += 1
        context.visitedDirs.insert(target.dirPath)

        var snapshot = DirectoryScanSnapshot()
        for item in entries {
            guard let values = try? item.resourceValues(forKeys: Self.directoryEntryKeys) else { continue }
            if values.isDirectory == true, values.isSymbolicLink != true {
                let childPath = item.path(percentEncoded: false)
                snapshot.subdirectories.insert(childPath)
                if let childMtime = values.contentModificationDate ?? statModificationDate(at: item) {
                    snapshot.childDirectories.append(
                        PendingWalkSubdirectory(url: item, dirPath: childPath, mtime: childMtime)
                    )
                }
            } else if item.pathExtension == "jsonl", values.isRegularFile == true {
                let filePath = item.path(percentEncoded: false)
                snapshot.files.insert(filePath)
                resolveDiscoveredItem(item, values: values, target: target, handlers: handlers, context: &context)
            }
        }
        return snapshot
    }

    mutating func resolveDiscoveredItem<SourceKind>(
        _ url: URL,
        values: URLResourceValues,
        target: DirectoryWalkTarget<SourceKind>,
        handlers: SessionStoreSyncHandlers<Entry, SourceKind>,
        context: inout SessionStoreWalkContext
    ) {
        let filePath = url.path(percentEncoded: false)
        let key = resolveCacheKey(forPath: filePath, url: url, sourceIndex: target.sourceIndex)
        context.activePaths.insert(filePath)
        context.activeKeys.insert(key)
        context.result.filesStatted += 1
        let file = DiscoveredSessionFile(
            url: url,
            cacheKey: key,
            kind: target.kind,
            mtime: values.contentModificationDate ?? .distantPast,
            size: max(0, values.fileSize ?? 0)
        )
        resolveAndRecord(file, handlers: handlers, context: &context)
    }

    mutating func restatHotFile<SourceKind>(
        forKey key: String,
        sources: [(roots: [URL], kind: SourceKind)],
        handlers: SessionStoreSyncHandlers<Entry, SourceKind>,
        context: inout SessionStoreWalkContext
    ) {
        guard let filePath = cacheKeyToPath[key],
              let sourceIndex = pathToSourceIndex[filePath],
              sourceIndex < sources.count else { return }

        context.result.hotPathsRestatted += 1
        context.result.filesStatted += 1

        let fileURL = URL(filePath: filePath)
        let values = try? fileURL.resourceValues(forKeys: Self.fileStatKeys)
        guard let values, values.isRegularFile == true else {
            if !FileManager.default.fileExists(atPath: filePath) {
                let parentPath = fileURL.deletingLastPathComponent().path(percentEncoded: false)
                trackedDirectories[parentPath]?.files.remove(filePath)
                removeTrackedFile(atPath: filePath, context: &context)
            }
            return
        }

        let file = DiscoveredSessionFile(
            url: fileURL,
            cacheKey: key,
            kind: sources[sourceIndex].kind,
            mtime: values.contentModificationDate ?? .distantPast,
            size: max(0, values.fileSize ?? 0)
        )
        resolveAndRecord(file, handlers: handlers, context: &context)
    }

    mutating func resolveAndRecord<SourceKind>(
        _ file: DiscoveredSessionFile<SourceKind>,
        handlers: SessionStoreSyncHandlers<Entry, SourceKind>,
        context: inout SessionStoreWalkContext
    ) {
        let changed = resolveFile(
            file,
            request: context.request,
            canReuse: handlers.canReuse,
            parse: handlers.parse,
            result: &context.result
        )
        if changed {
            context.updatedKeys.insert(file.cacheKey)
            context.dirty = true
        }
    }

    mutating func pruneTrackedDirectoryTree(at dirPath: String, context: inout SessionStoreWalkContext) {
        guard let removed = trackedDirectories.removeValue(forKey: dirPath) else { return }
        context.visitedDirs.insert(dirPath)
        for filePath in removed.files {
            removeTrackedFile(atPath: filePath, context: &context)
        }
        for childDir in removed.subdirectories {
            pruneTrackedDirectoryTree(at: childDir, context: &context)
        }
    }

    mutating func removeTrackedFile(atPath filePath: String, context: inout SessionStoreWalkContext) {
        pathToSourceIndex.removeValue(forKey: filePath)
        guard let key = pathToCacheKey.removeValue(forKey: filePath) else { return }
        cacheKeyToPath.removeValue(forKey: key)
        retryKeys.remove(key)
        context.activeKeys.insert(key)
        if cache.removeValue(forKey: key) {
            context.dirty = true
        }
    }

    mutating func resolveCacheKey(forPath filePath: String, url: URL, sourceIndex: Int) -> String {
        pathToSourceIndex[filePath] = sourceIndex
        if let existing = pathToCacheKey[filePath] {
            cacheKeyToPath[existing] = filePath
            return existing
        }
        let key = ProjectPathSanitizer.fileCacheKey(for: url)
        pathToCacheKey[filePath] = key
        cacheKeyToPath[key] = filePath
        return key
    }

    mutating func pruneInMemoryPathMaps(keepingPaths: Set<String>, keepingKeys: Set<String>) {
        pathToCacheKey = pathToCacheKey.filter { keepingPaths.contains($0.key) }
        pathToSourceIndex = pathToSourceIndex.filter { keepingPaths.contains($0.key) }
        cacheKeyToPath = cacheKeyToPath.filter { keepingKeys.contains($0.key) }
        retryKeys = retryKeys.intersection(keepingKeys)
    }

    func listDirectoryEntries(at url: URL) -> [URL]? {
        try? FileManager.default.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: Array(Self.directoryEntryKeys),
            options: [.skipsHiddenFiles]
        )
    }

    func statModificationDate(at url: URL) -> Date? {
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
        return values?.contentModificationDate
    }
}
