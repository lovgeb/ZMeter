import Foundation

struct AntigravityScanPlan {
    let now: Date
    let timeZone: TimeZone
    let cacheWindow: TranscriptCacheWindow
    let brainRoot: URL
    let manifestURL: URL
    let summariesDBURL: URL
    let forceFullScan: Bool
    let needsColdSweep: Bool
    let timeZoneChanged: Bool
    let hasCompletedFullScan: Bool
    let trackedBrainRootMtime: Date?
    let manifestCache: AntigravityManifestCache?
    let summariesCache: AntigravitySummariesState?
    let hotEntries: [String: AntigravityReader.CachedSession]
    let coldEntries: [String: AntigravityReader.CachedSession]
    let retryIDs: Set<String>
}

enum AntigravityScanStatus {
    case missingBrainRoot
    case transientReadError
    case warmCompleted(vanishedIDs: Set<String>, resolvedIDs: Set<String>)
    case fullWalkCompleted(activeIDs: Set<String>, brainRootMtime: Date?)
}

struct AntigravityScanOutcome {
    let status: AntigravityScanStatus
    let stats: AntigravityScanStats
    let parsedEntries: [String: AntigravityReader.CachedSession]
    let failedRetryIDs: Set<String>
    let fallbackLastWrite: Date?
    let updatedManifestCache: AntigravityManifestCache?
    let summariesProbe: AntigravitySummariesProbe
}

private struct AntigravityOutsideState {
    var stats = AntigravityScanStats()
    var parsedEntries: [String: AntigravityReader.CachedSession] = [:]
    var failedRetryIDs = Set<String>()
    var fallbackLastWrite: Date?
    var localDates: ReaderDateParsers?
}

private struct AntigravityCandidate {
    let sessionID: String
    let transcriptURL: URL
    let stat: TranscriptFileStat
    let minTimestamp: Double?
}

private struct AntigravityManifestResolved {
    let watermarks: [String: Date]
    let changed: Bool
    let updatedCache: AntigravityManifestCache?
}

extension AntigravityReader {
    func prepareScanPlan(forceFullScan: Bool) -> AntigravityScanPlan {
        lock.lock()
        defer { lock.unlock() }

        let now = nowProvider()
        let timeZone = timeZoneProvider()
        var calendar = Calendar.current
        calendar.timeZone = timeZone

        cache.loadTranscriptIfNeeded(name: cacheName, in: cacheDir, now: now)
        let cacheWindow = TranscriptCacheWindow.current(using: dates, now: now, calendar: calendar)
        let timeZoneChanged = cachedTimeZoneID != nil && cachedTimeZoneID != timeZone.identifier
        let needsColdSweep = shouldRunColdSweepLocked(now: now, forceFullScan: forceFullScan)

        return AntigravityScanPlan(
            now: now,
            timeZone: timeZone,
            cacheWindow: cacheWindow,
            brainRoot: brainRoot,
            manifestURL: tokscaleManifestURL,
            summariesDBURL: summariesDBURL,
            forceFullScan: forceFullScan,
            needsColdSweep: needsColdSweep,
            timeZoneChanged: timeZoneChanged,
            hasCompletedFullScan: hasCompletedFullScan,
            trackedBrainRootMtime: trackedBrainRootMtime,
            manifestCache: manifestCache,
            summariesCache: summariesCache,
            hotEntries: cache.hot,
            coldEntries: cache.cold,
            retryIDs: retryIDs
        )
    }

    func executeScanOutsideLock(plan: AntigravityScanPlan) -> AntigravityScanOutcome {
        let fileManager = FileManager.default
        let brainPath = plan.brainRoot.path(percentEncoded: false)
        var state = AntigravityOutsideState()

        guard fileManager.fileExists(atPath: brainPath) else {
            return makeMissingBrainRootOutcome(stats: state.stats)
        }

        let summariesProbe = probeRunningSession(dbURL: plan.summariesDBURL, cached: plan.summariesCache, now: plan.now)
        guard fileManager.isReadableFile(atPath: brainPath) else {
            return makeTransientErrorOutcome(stats: state.stats, summariesProbe: summariesProbe)
        }

        let brainMtime = (try? plan.brainRoot.resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate
        guard let manifestState = resolveManifestOutsideLock(plan: plan) else {
            return makeTransientErrorOutcome(stats: state.stats, summariesProbe: summariesProbe)
        }

        let needsFullWalk = !plan.hasCompletedFullScan
            || plan.forceFullScan
            || plan.needsColdSweep
            || plan.timeZoneChanged
            || brainMtime != plan.trackedBrainRootMtime
            || manifestState.changed

        if needsFullWalk {
            if plan.hasCompletedFullScan, plan.forceFullScan || plan.needsColdSweep {
                state.stats.coldReconciliationSweeps += 1
            }
            return runFullWalkOutsideLock(
                plan: plan,
                brainMtime: brainMtime,
                manifestState: manifestState,
                summariesProbe: summariesProbe,
                state: &state
            )
        }

        return runWarmRefreshOutsideLock(
            plan: plan,
            watermarks: manifestState.watermarks,
            summariesProbe: summariesProbe,
            state: &state
        )
    }
}

private extension AntigravityReader {
    func shouldRunColdSweepLocked(now: Date, forceFullScan: Bool) -> Bool {
        if forceFullScan { return true }
        guard hasCompletedFullScan, let lastColdSweepAt else { return false }
        return now.timeIntervalSince(lastColdSweepAt) >= coldReconciliationInterval
    }

    func makeMissingBrainRootOutcome(stats: AntigravityScanStats) -> AntigravityScanOutcome {
        AntigravityScanOutcome(
            status: .missingBrainRoot,
            stats: stats,
            parsedEntries: [:],
            failedRetryIDs: [],
            fallbackLastWrite: nil,
            updatedManifestCache: nil,
            summariesProbe: AntigravitySummariesProbe(
                isActive: false, openedDatabase: false, nextCache: nil, shouldClearCache: true
            )
        )
    }

    func makeTransientErrorOutcome(
        stats: AntigravityScanStats,
        summariesProbe: AntigravitySummariesProbe
    ) -> AntigravityScanOutcome {
        AntigravityScanOutcome(
            status: .transientReadError,
            stats: stats,
            parsedEntries: [:],
            failedRetryIDs: [],
            fallbackLastWrite: nil,
            updatedManifestCache: nil,
            summariesProbe: summariesProbe
        )
    }

    func resolveManifestOutsideLock(plan: AntigravityScanPlan) -> AntigravityManifestResolved? {
        switch loadTokscaleWatermarks(at: plan.manifestURL, cached: plan.manifestCache) {
        case .readError:
            nil
        case let .unchanged(map):
            AntigravityManifestResolved(watermarks: map, changed: false, updatedCache: nil)
        case let .updated(newCache):
            AntigravityManifestResolved(
                watermarks: newCache.watermarks, changed: true, updatedCache: newCache
            )
        }
    }

    func runWarmRefreshOutsideLock(
        plan: AntigravityScanPlan,
        watermarks: [String: Date],
        summariesProbe: AntigravitySummariesProbe,
        state: inout AntigravityOutsideState
    ) -> AntigravityScanOutcome {
        var vanishedIDs = Set<String>()
        var resolvedIDs = Set<String>()

        for sessionID in Set(plan.hotEntries.keys).union(plan.retryIDs) {
            state.stats.hotPathsRestatted += 1
            let transcriptURL = plan.brainRoot
                .appending(component: sessionID, directoryHint: .isDirectory)
                .appending(path: ".system_generated/logs/transcript.jsonl")
            guard let stat = statTranscriptOutsideLock(transcriptURL, state: &state) else {
                if !FileManager.default.fileExists(atPath: transcriptURL.path(percentEncoded: false)) {
                    vanishedIDs.insert(sessionID)
                }
                continue
            }
            let minTimestamp = computeMinTimestamp(for: sessionID, mtime: stat.mtime, watermarks: watermarks)
            if minTimestamp.coveredByWatermark {
                vanishedIDs.insert(sessionID)
                continue
            }
            resolvedIDs.insert(sessionID)
            let candidate = AntigravityCandidate(
                sessionID: sessionID, transcriptURL: transcriptURL, stat: stat, minTimestamp: minTimestamp.value
            )
            resolveTranscriptOutsideLock(candidate, plan: plan, state: &state)
        }

        return AntigravityScanOutcome(
            status: .warmCompleted(vanishedIDs: vanishedIDs, resolvedIDs: resolvedIDs),
            stats: state.stats,
            parsedEntries: state.parsedEntries,
            failedRetryIDs: state.failedRetryIDs,
            fallbackLastWrite: state.fallbackLastWrite,
            updatedManifestCache: nil,
            summariesProbe: summariesProbe
        )
    }

    func runFullWalkOutsideLock(
        plan: AntigravityScanPlan,
        brainMtime: Date?,
        manifestState: AntigravityManifestResolved,
        summariesProbe: AntigravitySummariesProbe,
        state: inout AntigravityOutsideState
    ) -> AntigravityScanOutcome {
        let sessionDirs: [URL]
        do {
            sessionDirs = try FileManager.default.contentsOfDirectory(
                at: plan.brainRoot,
                includingPropertiesForKeys: nil,
                options: .skipsHiddenFiles
            )
        } catch {
            return makeTransientErrorOutcome(stats: state.stats, summariesProbe: summariesProbe)
        }
        state.stats.directoriesVisited += 1

        var activeIDs = Set<String>()
        for dir in sessionDirs {
            let sessionID = dir.lastPathComponent
            let transcriptURL = dir.appending(path: ".system_generated/logs/transcript.jsonl")
            guard let stat = statTranscriptOutsideLock(transcriptURL, state: &state) else { continue }
            let minTimestamp = computeMinTimestamp(
                for: sessionID, mtime: stat.mtime, watermarks: manifestState.watermarks
            )
            if minTimestamp.coveredByWatermark { continue }
            activeIDs.insert(sessionID)
            let candidate = AntigravityCandidate(
                sessionID: sessionID, transcriptURL: transcriptURL, stat: stat, minTimestamp: minTimestamp.value
            )
            resolveTranscriptOutsideLock(candidate, plan: plan, state: &state)
        }

        return AntigravityScanOutcome(
            status: .fullWalkCompleted(activeIDs: activeIDs, brainRootMtime: brainMtime),
            stats: state.stats,
            parsedEntries: state.parsedEntries,
            failedRetryIDs: state.failedRetryIDs,
            fallbackLastWrite: state.fallbackLastWrite,
            updatedManifestCache: manifestState.updatedCache,
            summariesProbe: summariesProbe
        )
    }

    func statTranscriptOutsideLock(_ url: URL, state: inout AntigravityOutsideState) -> TranscriptFileStat? {
        state.stats.filesStatted += 1
        guard let values = try? url.resourceValues(
            forKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        ), values.isRegularFile == true else { return nil }
        return TranscriptFileStat(
            mtime: values.contentModificationDate ?? .distantPast,
            size: values.fileSize ?? 0
        )
    }

    func computeMinTimestamp(
        for sessionID: String,
        mtime: Date,
        watermarks: [String: Date]
    ) -> (coveredByWatermark: Bool, value: Double?) {
        guard let watermark = watermarks[sessionID] else { return (false, nil) }
        let cutoff = watermark == .distantFuture ? Date.distantFuture : watermark.addingTimeInterval(1.0)
        if mtime <= cutoff { return (true, nil) }
        return (false, cutoff.timeIntervalSince1970)
    }

    func resolveTranscriptOutsideLock(
        _ candidate: AntigravityCandidate,
        plan: AntigravityScanPlan,
        state: inout AntigravityOutsideState
    ) {
        let existing = plan.hotEntries[candidate.sessionID] ?? plan.coldEntries[candidate.sessionID]
        var parseAttempted = false
        var parseSucceeded = false

        let resolved = ReaderTranscriptCache.resolve(
            cached: existing,
            stat: candidate.stat,
            window: plan.cacheWindow,
            canReuse: { !plan.timeZoneChanged && $0.minTimestamp == candidate.minTimestamp },
            parse: { cached in
                parseAttempted = true
                state.stats.filesParsed += 1
                let parsers = state.localDates ?? {
                    let created = ReaderDateParsers()
                    created.syncTimeZone(plan.timeZone)
                    state.localDates = created
                    return created
                }()
                let parsed = tailParse(
                    candidate.transcriptURL, existing: cached, stat: candidate.stat,
                    minTimestamp: candidate.minTimestamp, window: plan.cacheWindow, dates: parsers
                )
                parseSucceeded = parsed != nil
                return parsed
            }
        )

        if let resolved, resolved.updated {
            state.parsedEntries[candidate.sessionID] = resolved.entry
        }
        if parseAttempted, !parseSucceeded {
            state.failedRetryIDs.insert(candidate.sessionID)
            if candidate.stat.mtime > (state.fallbackLastWrite ?? .distantPast) {
                state.fallbackLastWrite = candidate.stat.mtime
            }
        }
    }
}
