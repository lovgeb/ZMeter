import Foundation

extension T3SessionIndexStore {
    mutating func applyIncrementalDelta(
        _ batch: T3SessionDeltaBatch,
        watermark: T3SessionWatermark,
        signature: SQLiteFileSignature?,
        request: T3SessionSyncRequest
    ) -> Bool {
        let affectedKeys = collectAffectedKeys(batch: batch)
        var staged: [String: T3CachedSessionEntry] = [:]
        staged.reserveCapacity(affectedKeys.count)

        for key in affectedKeys {
            let existing = hot[key] ?? cold[key]
            let agentID = existing?.agentID
                ?? batch.finalizedBySession[key]?.agentID
                ?? batch.pendingBySession[key]?.agentID
                ?? "t3"
            var entry = existing ?? T3CachedSessionEntry(
                opaqueID: key,
                agentID: agentID,
                finalized: nil,
                pendingTurns: []
            )
            if let finalizedTurns = batch.finalizedBySession[key]?.turns {
                let folded = entry.foldFinalizedDelta(
                    finalizedTurns,
                    pricingResolver: request.pricingResolver,
                    maxTurnsPerSession: maxTurnsPerSession
                )
                guard folded else { return false }
            }
            let pendingRaw = batch.pendingBySession[key]?.turns ?? []
            entry.pendingTurns = T3CachedSessionEntry.sortTurns(pendingRaw).map(T3CachedPendingTurn.init)
            if entry.hasOutOfOrderPendingOnCappedSession(maxTurnsPerSession: maxTurnsPerSession) {
                return false
            }
            staged[key] = entry
        }

        commitStagedEntries(staged, now: request.now)
        metadata = T3SessionCacheMetadata(
            totalTurnCount: watermark.totalTurnCount,
            finalizedUpToRowID: watermark.maxRowID,
            pendingRowIDs: batch.nextPendingRowIDs.sorted(),
            supportsRowID: true,
            fileSignature: signature,
            timeZoneID: request.timeZoneID,
            maxTurnsPerSession: maxTurnsPerSession,
            pricingFingerprint: request.pricingFingerprint
        )
        hotDirty = true
        cachedIndexedSessions = nil
        compactStaleHot(now: request.now, recentlyUpdated: affectedKeys)
        return true
    }

    mutating func replaceAll(
        from batch: T3SessionDeltaBatch,
        watermark: T3SessionWatermark,
        signature: SQLiteFileSignature?,
        request: T3SessionSyncRequest,
        dates: ReaderDateParsers
    ) -> [IndexedSession] {
        var newCold: [String: T3CachedSessionEntry] = [:]
        var newHot: [String: T3CachedSessionEntry] = [:]
        let allKeys = Set(batch.finalizedBySession.keys).union(batch.pendingBySession.keys)
        var builtSessions: [IndexedSession] = []
        builtSessions.reserveCapacity(allKeys.count)

        for key in allKeys {
            let built = buildFullRebuildEntry(key: key, batch: batch, request: request, dates: dates)
            if isHot(built.entry, now: request.now) {
                newHot[key] = built.entry
            } else {
                newCold[key] = built.entry
            }
            if let session = built.session {
                builtSessions.append(session)
            }
        }

        cold = newCold
        hot = newHot
        metadata = T3SessionCacheMetadata(
            totalTurnCount: watermark.totalTurnCount,
            finalizedUpToRowID: watermark.supportsRowID ? watermark.maxRowID : 0,
            pendingRowIDs: watermark.supportsRowID ? batch.nextPendingRowIDs.sorted() : [],
            supportsRowID: watermark.supportsRowID,
            fileSignature: signature,
            timeZoneID: request.timeZoneID,
            maxTurnsPerSession: maxTurnsPerSession,
            pricingFingerprint: request.pricingFingerprint
        )
        coldDirty = true
        hotDirty = true
        forceColdWrite = true
        cachedIndexedSessions = builtSessions
        return builtSessions
    }

    mutating func materializeAll(
        dates: ReaderDateParsers,
        pricingResolver: LocalPricingResolver
    ) -> [IndexedSession] {
        if let cachedIndexedSessions {
            return cachedIndexedSessions
        }
        var sessions: [IndexedSession] = []
        sessions.reserveCapacity(cold.count + hot.count)
        for entry in cold.values {
            if let session = entry.materialize(
                dates: dates,
                pricingResolver: pricingResolver,
                maxTurnsPerSession: maxTurnsPerSession
            ) {
                sessions.append(session)
            }
        }
        for entry in hot.values {
            if let session = entry.materialize(
                dates: dates,
                pricingResolver: pricingResolver,
                maxTurnsPerSession: maxTurnsPerSession
            ) {
                sessions.append(session)
            }
        }
        cachedIndexedSessions = sessions
        return sessions
    }

    mutating func persistIfNeeded(now: Date) -> (coldWritten: Bool, hotWritten: Bool) {
        guard let cacheName, let meta = metadata else { return (false, false) }
        let writeCold = coldThrottle.shouldWriteCold(
            coldDirty: coldDirty,
            forceColdWrite: forceColdWrite,
            now: now
        )
        let writeHot = hotDirty
        guard writeCold || writeHot else { return (false, false) }

        let coldPayload: T3SessionColdCache? = writeCold ? T3SessionColdCache(sessions: cold) : nil
        let hotPayload: T3SessionHotCache? = writeHot ? makeHotPayload(meta: meta) : nil
        let result = ReaderDiskCache.savePartitioned(
            cold: coldPayload,
            hot: hotPayload,
            name: cacheName,
            in: cacheDir
        )
        if writeCold, result.coldSaved {
            coldThrottle.recordColdWrite(at: now)
            coldDirty = false
            forceColdWrite = false
        }
        if writeHot, result.hotSaved {
            hotDirty = false
        }
        return (result.coldSaved, result.hotSaved)
    }

    func matchesConfig(_ meta: T3SessionCacheMetadata, request: T3SessionSyncRequest) -> Bool {
        meta.timeZoneID == request.timeZoneID
            && meta.maxTurnsPerSession == maxTurnsPerSession
            && meta.pricingFingerprint == request.pricingFingerprint
    }
}

private extension T3SessionIndexStore {
    func makeHotPayload(meta: T3SessionCacheMetadata) -> T3SessionHotCache {
        T3SessionHotCache(
            totalTurnCount: meta.totalTurnCount,
            finalizedUpToRowID: meta.finalizedUpToRowID,
            pendingRowIDs: meta.pendingRowIDs,
            supportsRowID: meta.supportsRowID,
            fileSignature: meta.fileSignature,
            timeZoneID: meta.timeZoneID,
            maxTurnsPerSession: meta.maxTurnsPerSession,
            pricingFingerprint: meta.pricingFingerprint,
            sessions: hot
        )
    }

    func buildFullRebuildEntry(
        key: String,
        batch: T3SessionDeltaBatch,
        request: T3SessionSyncRequest,
        dates: ReaderDateParsers
    ) -> (entry: T3CachedSessionEntry, session: IndexedSession?) {
        let finBucket = batch.finalizedBySession[key]
        let pendBucket = batch.pendingBySession[key]
        let agentID = finBucket?.agentID ?? pendBucket?.agentID ?? "t3"
        let sortedFin = T3CachedSessionEntry.sortTurns(finBucket?.turns ?? [])
        let sortedPend = T3CachedSessionEntry.sortTurns(pendBucket?.turns ?? [])

        let finalizedSnapshot = T3SessionFoldSnapshot.build(
            opaqueID: key,
            agentID: agentID,
            sortedTurns: sortedFin,
            pricingResolver: request.pricingResolver,
            maxTurnsPerSession: maxTurnsPerSession
        )
        let entry = T3CachedSessionEntry(
            opaqueID: key,
            agentID: agentID,
            finalized: finalizedSnapshot,
            pendingTurns: sortedPend.map(T3CachedPendingTurn.init)
        )

        let session: IndexedSession?
        if entry.hasOutOfOrderPendingOnCappedSession(maxTurnsPerSession: maxTurnsPerSession) {
            let allTurns = T3CachedSessionEntry.sortTurns(sortedFin + sortedPend)
            session = T3SessionFoldSnapshot.build(
                opaqueID: key,
                agentID: agentID,
                sortedTurns: allTurns,
                pricingResolver: request.pricingResolver,
                maxTurnsPerSession: maxTurnsPerSession
            )?.toIndexedSession(dates: dates)
        } else {
            session = entry.materialize(
                dates: dates,
                pricingResolver: request.pricingResolver,
                maxTurnsPerSession: maxTurnsPerSession
            )
        }
        return (entry, session)
    }

    func isHot(_ entry: T3CachedSessionEntry, now: Date) -> Bool {
        if !entry.pendingTurns.isEmpty { return true }
        return now.timeIntervalSince(entry.latestActivity) <= hotWindow
    }

    func collectAffectedKeys(batch: T3SessionDeltaBatch) -> Set<String> {
        var keys = Set(batch.finalizedBySession.keys)
        keys.formUnion(batch.pendingBySession.keys)
        for (key, entry) in hot where !entry.pendingTurns.isEmpty {
            keys.insert(key)
        }
        for (key, entry) in cold where !entry.pendingTurns.isEmpty {
            keys.insert(key)
        }
        return keys
    }

    mutating func commitStagedEntries(_ staged: [String: T3CachedSessionEntry], now _: Date) {
        for (key, entry) in staged {
            if entry.isEmpty {
                if hot.removeValue(forKey: key) != nil { hotDirty = true }
                if cold.removeValue(forKey: key) != nil { coldDirty = true }
                continue
            }
            hot[key] = entry
            hotDirty = true
            if cold.removeValue(forKey: key) != nil {
                coldDirty = true
            }
        }
    }

    mutating func compactStaleHot(now: Date, recentlyUpdated: Set<String>) {
        guard coldThrottle.canWriteCold(now: now) || forceColdWrite else { return }
        var staleKeys: [String] = []
        for (key, entry) in hot where !recentlyUpdated.contains(key) {
            if !isHot(entry, now: now) {
                staleKeys.append(key)
            }
        }
        guard !staleKeys.isEmpty else { return }
        for key in staleKeys {
            if let entry = hot.removeValue(forKey: key) {
                cold[key] = entry
            }
        }
        coldDirty = true
        hotDirty = true
    }
}
