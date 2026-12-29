import Foundation

extension AntigravityReader {
    func commitScanOutcome(_ outcome: AntigravityScanOutcome, plan: AntigravityScanPlan) -> AntigravitySummary {
        lock.lock()
        defer { lock.unlock() }

        var stats = outcome.stats
        applySummariesProbeLocked(outcome.summariesProbe)

        switch outcome.status {
        case .missingBrainRoot:
            clearMissingBrainRootStateLocked(now: plan.now)
            storedLastScanStats = stats
            return AntigravitySummary()

        case .transientReadError:
            if cachedBaseSummary == nil {
                rebuildCachedSummaryLocked(nowHourStamp: plan.cacheWindow.nowHourStamp, stats: &stats)
            }
            storedLastScanStats = stats
            return finalizeSummaryLocked(
                plan: plan, fallbackLastWrite: nil, hasActiveRunning: outcome.summariesProbe.isActive
            )

        case let .warmCompleted(vanishedIDs, resolvedIDs):
            let dirty = applyWarmChangesLocked(
                outcome: outcome, vanishedIDs: vanishedIDs, resolvedIDs: resolvedIDs, now: plan.now
            )
            return finishCommitLocked(dirty: dirty, outcome: outcome, plan: plan, stats: &stats)

        case let .fullWalkCompleted(activeIDs, brainRootMtime):
            if let updatedManifest = outcome.updatedManifestCache {
                manifestCache = updatedManifest
            }
            let dirty = applyFullWalkChangesLocked(
                outcome: outcome, activeIDs: activeIDs, brainRootMtime: brainRootMtime, plan: plan
            )
            return finishCommitLocked(dirty: dirty || plan.timeZoneChanged, outcome: outcome, plan: plan, stats: &stats)
        }
    }
}

private extension AntigravityReader {
    func finishCommitLocked(
        dirty: Bool,
        outcome: AntigravityScanOutcome,
        plan: AntigravityScanPlan,
        stats: inout AntigravityScanStats
    ) -> AntigravitySummary {
        cachedTimeZoneID = plan.timeZone.identifier
        if cachedBaseSummary == nil || dirty {
            rebuildCachedSummaryLocked(nowHourStamp: plan.cacheWindow.nowHourStamp, stats: &stats)
        }
        storedLastScanStats = stats
        return finalizeSummaryLocked(
            plan: plan,
            fallbackLastWrite: outcome.fallbackLastWrite,
            hasActiveRunning: outcome.summariesProbe.isActive
        )
    }

    func applySummariesProbeLocked(_ probe: AntigravitySummariesProbe) {
        if probe.openedDatabase { recordDatabaseOpenLocked() }
        if probe.shouldClearCache {
            summariesCache = nil
        } else if let nextCache = probe.nextCache {
            summariesCache = nextCache
        }
    }

    func applyWarmChangesLocked(
        outcome: AntigravityScanOutcome,
        vanishedIDs: Set<String>,
        resolvedIDs: Set<String>,
        now: Date
    ) -> Bool {
        var dailyDirty = false
        var updatedIDs = Set<String>()
        for (sessionID, entry) in outcome.parsedEntries {
            cache.set(
                entry, forKey: sessionID, wasCached: cache[sessionID] != nil, now: now,
                activityDate: PartitionedDictionaryCache<CachedSession>.transcriptActivityDate(for:)
            )
            updatedIDs.insert(sessionID)
            dailyDirty = true
        }
        for vanished in vanishedIDs {
            retryIDs.remove(vanished)
            if cache.removeValue(forKey: vanished) { dailyDirty = true }
        }
        retryIDs.subtract(resolvedIDs)
        retryIDs.formUnion(outcome.failedRetryIDs)

        if dailyDirty || cache.hasPendingLegacyMigration {
            cache.compactStaleHot(
                now: now, recentlyUpdated: updatedIDs,
                activityDate: PartitionedDictionaryCache<CachedSession>.transcriptActivityDate(for:)
            )
            if let cacheName { cache.persistIfNeeded(name: cacheName, in: cacheDir, now: now) }
        }
        return dailyDirty
    }

    func applyFullWalkChangesLocked(
        outcome: AntigravityScanOutcome,
        activeIDs: Set<String>,
        brainRootMtime: Date?,
        plan: AntigravityScanPlan
    ) -> Bool {
        let previousCount = cache.cold.count + cache.hot.count
        var updatedIDs = Set<String>()
        for (sessionID, entry) in outcome.parsedEntries {
            cache.set(
                entry, forKey: sessionID, wasCached: cache[sessionID] != nil, now: plan.now,
                activityDate: PartitionedDictionaryCache<CachedSession>.transcriptActivityDate(for:)
            )
            updatedIDs.insert(sessionID)
        }
        cache.finishTranscriptSync(
            keeping: activeIDs, updatedKeys: updatedIDs, name: cacheName, in: cacheDir, now: plan.now
        )
        let currentCount = cache.cold.count + cache.hot.count
        trackedBrainRootMtime = brainRootMtime
        hasCompletedFullScan = true
        if plan.forceFullScan || plan.needsColdSweep || lastColdSweepAt == nil {
            lastColdSweepAt = plan.now
        }
        retryIDs = outcome.failedRetryIDs.intersection(activeIDs)
        return currentCount != previousCount || !updatedIDs.isEmpty
    }

    func rebuildCachedSummaryLocked(nowHourStamp: String, stats: inout AntigravityScanStats) {
        var merged = AntigravitySummary()
        var replies: [AntigravityModelReply] = []
        cache.forEachEntry { _, entry in
            merged.merge(entry, mtime: Date(timeIntervalSince1970: entry.mtime), nowHourStamp: nowHourStamp)
            if let modelDate = entry.latestModelDate, let model = entry.latestModel {
                replies.append(AntigravityModelReply(date: Date(timeIntervalSince1970: modelDate), model: model))
            }
        }
        dailyRevision &+= 1
        merged.dailyRevision = dailyRevision
        cachedBaseSummary = merged
        cachedSummaryHourStamp = nowHourStamp
        cachedModelReplies = replies.sorted { $0.date > $1.date }
        stats.summaryMerges += 1
        storedSummaryMergeCount += 1
    }

    func finalizeSummaryLocked(
        plan: AntigravityScanPlan,
        fallbackLastWrite: Date?,
        hasActiveRunning: Bool
    ) -> AntigravitySummary {
        var result = cachedBaseSummary ?? AntigravitySummary(dailyRevision: dailyRevision)
        if cachedSummaryHourStamp != plan.cacheWindow.nowHourStamp {
            result.currentHour = computeCurrentHourStatsLocked(nowHourStamp: plan.cacheWindow.nowHourStamp)
            cachedBaseSummary?.currentHour = result.currentHour
            cachedSummaryHourStamp = plan.cacheWindow.nowHourStamp
        }
        result.liveModels = computeLiveModelsLocked(now: plan.cacheWindow.now)
        if let fallbackLastWrite, fallbackLastWrite > (result.lastWrite ?? .distantPast) {
            result.lastWrite = fallbackLastWrite
        }
        if hasActiveRunning {
            result.lastWrite = max(result.lastWrite ?? .distantPast, plan.cacheWindow.now)
        }
        return result
    }

    func computeLiveModelsLocked(now: Date) -> [String] {
        guard !cachedModelReplies.isEmpty else { return [] }
        var seen = Set<String>()
        var live: [String] = []
        for reply in cachedModelReplies {
            if now.timeIntervalSince(reply.date) > Self.liveWindow { break }
            if seen.insert(reply.model).inserted { live.append(reply.model) }
        }
        return live
    }

    func computeCurrentHourStatsLocked(nowHourStamp: String) -> ReaderHourStats? {
        var current: ReaderHourStats?
        for entry in cache.hot.values where entry.hourStamp == nowHourStamp && entry.hourTokens > 0 {
            var next = current ?? ReaderHourStats()
            next.add(ReaderHourStats(tokens: entry.hourTokens, messages: entry.hourMessages))
            current = next
        }
        return current
    }

    func clearMissingBrainRootStateLocked(now: Date) {
        summariesCache = nil
        trackedBrainRootMtime = nil
        hasCompletedFullScan = false
        lastColdSweepAt = nil
        retryIDs.removeAll()
        cachedBaseSummary = nil
        cachedSummaryHourStamp = nil
        cachedModelReplies = []
        cache.clearAndPersist(name: cacheName, in: cacheDir, now: now)
    }
}
