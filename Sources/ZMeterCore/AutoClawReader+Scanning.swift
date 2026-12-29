import Foundation

extension AutoClawReader {
    func shouldRunColdSweep(now: Date, forceFullScan: Bool) -> Bool {
        if forceFullScan { return true }
        guard hasCompletedFullScan, let lastColdSweepAt else { return false }
        return now.timeIntervalSince(lastColdSweepAt) >= coldReconciliationInterval
    }

    func canUseWarmPath(forceFullScan: Bool, needsColdSweep: Bool, timeZoneChanged: Bool) -> Bool {
        guard hasCompletedFullScan, !forceFullScan, !needsColdSweep, !timeZoneChanged else {
            return false
        }
        return !topLevelDirectoriesChanged()
    }

    func topLevelDirectoriesChanged() -> Bool {
        let roots = traceRoots
        if roots.count != trackedRootMtimes.count {
            return true
        }
        for root in roots {
            let rootPath = root.path(percentEncoded: false)
            guard let previousMtime = trackedRootMtimes[rootPath] else { return true }
            if statModificationDate(at: root) != previousMtime {
                return true
            }
        }
        for (tracesPath, previousMtime) in trackedTracesMtimes {
            let tracesURL = URL(filePath: tracesPath)
            if statModificationDate(at: tracesURL) != previousMtime {
                return true
            }
        }
        return false
    }

    func runWarmRefresh(now: Date, pass: inout AutoClawPassContext) {
        var alreadyResolved = Set<String>()
        for runPath in hotRunDirectories() {
            let runURL = URL(filePath: runPath)
            let currentMtime = statModificationDate(at: runURL)
            if currentMtime != trackedRunMtimes[runPath] {
                rescanHotRunDirectory(
                    runURL,
                    runPath: runPath,
                    currentMtime: currentMtime,
                    alreadyResolved: &alreadyResolved,
                    pass: &pass
                )
            }
        }

        let trackedHotKeys = Set(cache.hot.keys).union(retryPaths)
        for key in trackedHotKeys where !alreadyResolved.contains(key) {
            restatTrackedTranscript(key: key, pass: &pass)
        }

        if pass.dailyDirty || cache.hasPendingLegacyMigration {
            cache.compactStaleHot(
                now: now,
                recentlyUpdated: pass.updatedPaths,
                activityDate: PartitionedDictionaryCache<CachedFile>.transcriptActivityDate(for:)
            )
            if let cacheName {
                cache.persistIfNeeded(name: cacheName, in: cacheDir, now: now)
            }
        }
    }

    func hotRunDirectories() -> Set<String> {
        var runPaths = Set<String>()
        for key in cache.hot.keys {
            runPaths.insert(URL(filePath: key).deletingLastPathComponent().path(percentEncoded: false))
        }
        for key in retryPaths {
            runPaths.insert(URL(filePath: key).deletingLastPathComponent().path(percentEncoded: false))
        }
        return runPaths
    }

    func rescanHotRunDirectory(
        _ runURL: URL,
        runPath: String,
        currentMtime: Date?,
        alreadyResolved: inout Set<String>,
        pass: inout AutoClawPassContext
    ) {
        let previousFiles = trackedRunFiles[runPath] ?? []
        guard let currentMtime, let files = listTranscriptDirectory(at: runURL) else {
            pruneMissingRunDirectory(
                runPath: runPath,
                previousFiles: previousFiles,
                alreadyResolved: &alreadyResolved,
                pass: &pass
            )
            return
        }

        pass.stats.directoriesVisited += 1
        var currentFiles = Set<String>()
        for file in files where file.lastPathComponent.hasPrefix("transcript-") {
            let key = file.path(percentEncoded: false)
            currentFiles.insert(key)
            alreadyResolved.insert(key)
            resolveFile(file, key: key, pass: &pass)
        }

        for vanished in previousFiles where !currentFiles.contains(vanished) {
            retryPaths.remove(vanished)
            if cache.removeValue(forKey: vanished) {
                pass.dailyDirty = true
            }
            alreadyResolved.insert(vanished)
        }
        trackedRunMtimes[runPath] = currentMtime
        trackedRunFiles[runPath] = currentFiles
    }

    func pruneMissingRunDirectory(
        runPath: String,
        previousFiles: Set<String>,
        alreadyResolved: inout Set<String>,
        pass: inout AutoClawPassContext
    ) {
        guard !FileManager.default.fileExists(atPath: runPath) else { return }
        trackedRunMtimes.removeValue(forKey: runPath)
        trackedRunFiles.removeValue(forKey: runPath)
        for key in previousFiles {
            retryPaths.remove(key)
            if cache.removeValue(forKey: key) {
                pass.dailyDirty = true
            }
            alreadyResolved.insert(key)
        }
    }

    func restatTrackedTranscript(key: String, pass: inout AutoClawPassContext) {
        pass.stats.hotPathsRestatted += 1
        let file = URL(filePath: key)
        guard let stat = statTranscriptFile(file, stats: &pass.stats) else {
            if !FileManager.default.fileExists(atPath: key) {
                retryPaths.remove(key)
                let runPath = file.deletingLastPathComponent().path(percentEncoded: false)
                trackedRunFiles[runPath]?.remove(key)
                if cache.removeValue(forKey: key) {
                    pass.dailyDirty = true
                }
            }
            return
        }
        resolveTranscript(file: file, key: key, stat: stat, pass: &pass)
    }

    func runDirectoryWalk(now: Date, pass: inout AutoClawPassContext) {
        let fileManager = FileManager.default
        var walk = AutoClawWalkState()

        for root in traceRoots {
            let rootPath = root.path(percentEncoded: false)
            let rootMtime = statModificationDate(at: root)
            walk.nextRootMtimes[rootPath] = rootMtime
            guard rootMtime != nil,
                  let accountDirs = try? fileManager.contentsOfDirectory(
                      at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
                  ) else { continue }
            pass.stats.directoriesVisited += 1

            for account in accountDirs {
                let traces = account.appending(path: "runtime/traces")
                let tracesPath = traces.path(percentEncoded: false)
                let tracesMtime = statModificationDate(at: traces)
                walk.nextTracesMtimes[tracesPath] = tracesMtime
                guard tracesMtime != nil,
                      let runDirs = try? fileManager.contentsOfDirectory(
                          at: traces,
                          includingPropertiesForKeys: [.contentModificationDateKey],
                          options: .skipsHiddenFiles
                      ) else { continue }
                pass.stats.directoriesVisited += 1

                for run in runDirs {
                    scanRunDirectory(run, walk: &walk, pass: &pass)
                }
            }
        }

        let trackedHotKeys = Set(cache.hot.keys).union(retryPaths)
        for key in trackedHotKeys where walk.seenPaths.contains(key) && !walk.stattedDuringWalk.contains(key) {
            restatTrackedTranscript(key: key, pass: &pass)
        }

        let previousCount = cache.cold.count + cache.hot.count
        cache.finishTranscriptSync(
            keeping: walk.seenPaths, updatedKeys: pass.updatedPaths, name: cacheName, in: cacheDir, now: now
        )
        let currentCount = cache.cold.count + cache.hot.count
        if currentCount != previousCount || !pass.updatedPaths.isEmpty {
            pass.dailyDirty = true
        }
        retryPaths = retryPaths.intersection(walk.seenPaths)
        trackedRootMtimes = walk.nextRootMtimes
        trackedTracesMtimes = walk.nextTracesMtimes
        trackedRunMtimes = walk.nextRunMtimes
        trackedRunFiles = walk.nextRunFiles
        hasCompletedFullScan = true
    }

    func scanRunDirectory(_ run: URL, walk: inout AutoClawWalkState, pass: inout AutoClawPassContext) {
        let runPath = run.path(percentEncoded: false)
        let runMtime = (try? run.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        if let runMtime {
            walk.nextRunMtimes[runPath] = runMtime
        }
        if !pass.forceRestatAll,
           let runMtime,
           trackedRunMtimes[runPath] == runMtime,
           let knownFiles = trackedRunFiles[runPath]
        {
            walk.nextRunFiles[runPath] = knownFiles
            walk.seenPaths.formUnion(knownFiles)
            return
        }

        guard let files = listTranscriptDirectory(at: run) else { return }
        pass.stats.directoriesVisited += 1

        var discovered = Set<String>()
        for file in files where file.lastPathComponent.hasPrefix("transcript-") {
            let key = file.path(percentEncoded: false)
            discovered.insert(key)
            walk.seenPaths.insert(key)
            walk.stattedDuringWalk.insert(key)
            resolveFile(file, key: key, pass: &pass)
        }
        walk.nextRunFiles[runPath] = discovered
    }

    func listTranscriptDirectory(at url: URL) -> [URL]? {
        try? FileManager.default.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
            options: .skipsHiddenFiles
        )
    }

    func resolveFile(_ file: URL, key: String, pass: inout AutoClawPassContext) {
        guard let stat = statTranscriptFile(file, stats: &pass.stats) else { return }
        resolveTranscript(file: file, key: key, stat: stat, pass: &pass)
    }

    func resolveTranscript(
        file: URL,
        key: String,
        stat: TranscriptFileStat,
        pass: inout AutoClawPassContext
    ) {
        var parseAttempted = false
        var parseSucceeded = false
        var filesParsedDelta = 0
        let forceReparse = pass.forceReparse
        let window = pass.window
        let updatedBefore = pass.updatedPaths.count

        _ = cache.resolveTranscript(
            key: key,
            stat: stat,
            window: window,
            updatedKeys: &pass.updatedPaths,
            canReuse: { _ in !forceReparse },
            parse: { existing in
                parseAttempted = true
                filesParsedDelta += 1
                let parsed = tailParse(file, existing: existing, stat: stat, window: window)
                parseSucceeded = parsed != nil
                return parsed
            }
        )
        pass.stats.filesParsed += filesParsedDelta

        if pass.updatedPaths.count != updatedBefore {
            pass.dailyDirty = true
        }
        if parseAttempted, !parseSucceeded {
            retryPaths.insert(key)
            if stat.mtime > (pass.fallbackLastWrite ?? .distantPast) {
                pass.fallbackLastWrite = stat.mtime
            }
        } else {
            retryPaths.remove(key)
        }
    }

    func rebuildCachedSummary(nowHourStamp: String, stats: inout AutoClawScanStats) {
        var merged = AutoClawSummary()
        cache.forEachEntry { _, entry in
            merged.merge(
                entry,
                mtime: Date(timeIntervalSince1970: entry.mtime),
                nowHourStamp: nowHourStamp
            )
        }
        dailyRevision &+= 1
        merged.dailyRevision = dailyRevision
        cachedSummary = merged
        cachedSummaryHourStamp = nowHourStamp
        stats.summaryMerges += 1
        summaryMergeCount += 1
    }

    func finalizeSummary(nowHourStamp: String, fallbackLastWrite: Date?) -> AutoClawSummary {
        var result = cachedSummary ?? AutoClawSummary(dailyRevision: dailyRevision)
        if cachedSummaryHourStamp != nowHourStamp {
            result.currentHour = computeCurrentHourStats(nowHourStamp: nowHourStamp)
            cachedSummary?.currentHour = result.currentHour
            cachedSummaryHourStamp = nowHourStamp
        }
        if let fallbackLastWrite, fallbackLastWrite > (result.lastWrite ?? .distantPast) {
            result.lastWrite = fallbackLastWrite
        }
        return result
    }

    func computeCurrentHourStats(nowHourStamp: String) -> ReaderHourStats? {
        var current: ReaderHourStats?
        for entry in cache.hot.values where entry.hourStamp == nowHourStamp && entry.hourTokens > 0 {
            var next = current ?? ReaderHourStats()
            next.add(ReaderHourStats(tokens: entry.hourTokens, messages: entry.hourMessages))
            current = next
        }
        return current
    }

    func statModificationDate(at url: URL) -> Date? {
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
        return values?.contentModificationDate
    }

    func statTranscriptFile(_ file: URL, stats: inout AutoClawScanStats) -> TranscriptFileStat? {
        stats.filesStatted += 1
        guard let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]) else {
            return nil
        }
        return TranscriptFileStat(
            mtime: values.contentModificationDate ?? .distantPast,
            size: values.fileSize ?? 0
        )
    }

    func tailParse(
        _ file: URL,
        existing: CachedFile?,
        stat: TranscriptFileStat,
        window: TranscriptCacheWindow
    ) -> CachedFile? {
        guard let result = TranscriptTailParser(dates: dates).parse(
            file,
            existing: existing,
            window: window,
            prefilter: { $0.range(of: Self.assistantNeedle) != nil && $0.range(of: Self.usageNeedle) != nil },
            extract: { entry in
                guard entry["entryType"] as? String == "assistant" else { return nil }
                let body = (entry["payload"] as? [String: Any])?["data"] as? [String: Any]
                guard let body, let usage = body["usage"] as? [String: Any] else { return nil }
                let date = (entry["committedAt"] as? String).flatMap(dates.parseISO8601)
                guard let date else { return nil }

                let input = SafeNumerics.clampNonNegative((usage["input"] as? NSNumber)?.intValue ?? 0)
                let output = SafeNumerics.clampNonNegative((usage["output"] as? NSNumber)?.intValue ?? 0)
                let cacheRead = SafeNumerics.clampNonNegative((usage["cacheRead"] as? NSNumber)?.intValue ?? 0)
                let cacheWrite = SafeNumerics.clampNonNegative((usage["cacheWrite"] as? NSNumber)?.intValue ?? 0)
                let rawModel = ((body["model"] as? [String: Any])?["model"] as? String)
                    .flatMap { $0.isEmpty ? nil : $0 } ?? "unknown"
                let row = DayModelUsage(
                    messages: 1, input: input, output: output, cacheRead: cacheRead, cacheWrite: cacheWrite
                )
                return TranscriptTailRecord(date: date, rawModel: rawModel, usage: row)
            }
        ) else { return nil }

        return CachedFile(
            mtime: stat.mtimeSec, size: stat.size, offset: result.offset, daily: result.daily,
            last: result.last, hourTokens: result.hourTokens, hourMessages: result.hourMessages,
            hourStamp: result.hourStamp
        )
    }
}
